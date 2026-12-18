package digital.dropoff.mobile.diagnostics

import android.os.SystemClock
import digital.dropoff.mobile.core.LibXrayBridge
import digital.dropoff.mobile.connection.ConnectionProfile
import digital.dropoff.mobile.connection.ConnectionProfilePolicy
import digital.dropoff.mobile.core.XrayConfigFactory
import digital.dropoff.mobile.data.ProxyNode
import digital.dropoff.mobile.privacy.DnsSettings
import digital.dropoff.mobile.security.LocalProxyCredentials
import digital.dropoff.mobile.security.LocalProxySecurityPolicy
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStream
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import kotlin.math.abs
import kotlin.math.roundToLong

/**
 * Temporary, loopback-only probe engine. It starts a short-lived Xray instance with one
 * authenticated SOCKS inbound per node, maps each inbound to that node's outbound, runs
 * the selected request, and stops Xray in finally. It must only be invoked while the VPN
 * service's managed Xray instance is stopped.
 */
class ObservatoryProbeEngine(private val bridge: LibXrayBridge) {
    fun probe(
        nodes: List<ProxyNode>,
        groupId: String,
        dnsSettings: DnsSettings,
        method: PingMethod,
        rounds: Int = 1,
        connectionProfiles: Map<String, ConnectionProfile> = emptyMap(),
        onProgress: (completed: Int, total: Int) -> Unit = { _, _ -> },
    ): List<NodeProbeResult> {
        require(nodes.isNotEmpty()) { "Нет узлов для проверки" }
        require(rounds in 1..5) { "Количество проходов должно быть от 1 до 5" }
        require(nodes.map { it.tag }.distinct().size == nodes.size) { "В группе обнаружены повторяющиеся node tags" }
        require(nodes.all { it.tag.isNotBlank() && it.address.isNotBlank() }) { "Узел содержит пустой tag или address" }

        val samples = nodes.associate { it.tag to mutableListOf<ProbeSample>() }
        val total = nodes.size * rounds
        var completed = 0

        if (method == PingMethod.ICMP_ECHO) {
            repeat(rounds) {
                val round = runParallel(nodes) { node -> probeIcmp(node) }
                round.forEach { (tag, result) ->
                    samples.getValue(tag).add(result)
                    completed++
                    onProgress(completed, total)
                }
            }
        } else {
            // A small number of local listeners keeps the temporary config bounded while
            // allowing more than libXray pingBatch's five-item limit to be scanned.
            nodes.chunked(MAX_NODES_PER_ENGINE).forEach { chunk ->
                val credentials = allocateCredentials(chunk)
                var probeStartAttempted = false
                try {
                    val existing = bridge.invoke("getXrayState").optBoolean("running")
                    check(!existing) { "Xray уже запущен. Сначала заверши активную VPN-сессию или восстановление runtime." }
                    val config = buildProbeConfig(chunk, dnsSettings, credentials, connectionProfiles)
                    // Set before the native call: runXray can partially start and then fail.
                    probeStartAttempted = true
                    bridge.startProbe(config)

                    repeat(rounds) {
                        val round = runParallel(chunk) { node ->
                            probeViaOutbound(credentials.getValue(node.tag), method)
                        }
                        round.forEach { (tag, result) ->
                            samples.getValue(tag).add(result)
                            completed++
                            onProgress(completed, total)
                        }
                    }
                } catch (error: Exception) {
                    chunk.forEach { node ->
                        repeat(rounds - samples.getValue(node.tag).size) {
                            samples.getValue(node.tag).add(ProbeSample(false, null, error.message ?: "Xray probe failed"))
                            completed++
                            onProgress(completed, total)
                        }
                    }
                } finally {
                    if (probeStartAttempted) bridge.stopProbe()
                }
            }
        }

        val checkedAt = System.currentTimeMillis()
        return nodes.map { node -> aggregate(groupId, node.tag, method, samples.getValue(node.tag), checkedAt) }
    }

    /**
     * Baseline first, then a bounded handshake recovery matrix for failed HTTP probes.
     * Each candidate is tested in an isolated temporary Xray lifecycle; Mux is not
     * varied because it cannot repair a failed TLS/VLESS handshake.
     */
    fun probeAdaptive(
        nodes: List<ProxyNode>,
        groupId: String,
        dnsSettings: DnsSettings,
        method: PingMethod,
        rounds: Int = 1,
        savedProfiles: Map<String, ConnectionProfile> = emptyMap(),
        onProgress: (completed: Int, total: Int) -> Unit = { _, _ -> },
    ): List<NodeProbeResult> {
        val baseline = probe(nodes, groupId, dnsSettings, method, rounds, savedProfiles) { done, total ->
            onProgress(done, total)
        }
        if (method !in setOf(PingMethod.HTTP_GET, PingMethod.HTTP_HEAD)) return baseline

        val results = baseline.associateBy { it.nodeTag }.toMutableMap()
        val candidates = ConnectionProfilePolicy.recoveryCandidates()
        val failed = nodes.filter {
            results[it.tag]?.isReachable != true && ConnectionProfilePolicy.supportsTlsRecovery(it)
        }
        if (failed.isEmpty()) return baseline

        val progressTotal = nodes.size + failed.size * candidates.size
        var progress = nodes.size
        onProgress(progress, progressTotal)
        failed.forEach { node ->
            val baselineResult = results.getValue(node.tag)
            val saved = savedProfiles[ConnectionProfilePolicy.key(node)]
            var tried = 0
            var recovered: NodeProbeResult? = null
            for (candidate in candidates) {
                if (candidate == saved) continue
                val attempt = probe(
                    nodes = listOf(node),
                    groupId = groupId,
                    dnsSettings = dnsSettings,
                    method = method,
                    rounds = 1,
                    connectionProfiles = mapOf(ConnectionProfilePolicy.key(node) to candidate),
                ).first()
                tried++
                progress++
                onProgress(progress, progressTotal)
                if (attempt.isReachable) {
                    recovered = attempt.copy(
                        connectionProfile = candidate,
                        recoveryAttempted = true,
                        recoveryCandidatesTried = tried,
                    )
                    break
                }
            }
            results[node.tag] = recovered ?: baselineResult.copy(
                recoveryAttempted = true,
                recoveryCandidatesTried = tried,
            )
        }
        onProgress(progressTotal, progressTotal)
        return nodes.map { results.getValue(it.tag) }
    }

    private fun allocateCredentials(nodes: List<ProxyNode>): Map<String, LocalProxyCredentials> {
        val allocated = linkedMapOf<String, LocalProxyCredentials>()
        nodes.forEach { node ->
            allocated[node.tag] = LocalProxySecurityPolicy.createSession(allocated.values.map { it.port }.toSet())
        }
        return allocated
    }

    private fun buildProbeConfig(
        nodes: List<ProxyNode>,
        dnsSettings: DnsSettings,
        credentials: Map<String, LocalProxyCredentials>,
        connectionProfiles: Map<String, ConnectionProfile>,
    ): JSONObject {
        val firstNodeConfig = XrayConfigFactory.nodeProbe(nodes.first(), dnsSettings)
        val outbounds = JSONArray()
        val inbounds = JSONArray()
        val rules = JSONArray()

        nodes.forEachIndexed { index, node ->
            val rawOutbound = connectionProfiles[ConnectionProfilePolicy.key(node)]?.let { ConnectionProfilePolicy.apply(node.outboundJson, it) } ?: node.outboundJson
            val outbound = JSONObject(rawOutbound).put("tag", node.tag)
            outbounds.put(outbound)

            val inboundTag = "dropoff-observatory-$index"
            val session = credentials.getValue(node.tag)
            inbounds.put(
                JSONObject()
                    .put("tag", inboundTag)
                    .put("listen", "127.0.0.1")
                    .put("port", session.port)
                    .put("protocol", "socks")
                    .put("settings", JSONObject()
                        .put("auth", "password")
                        .put("users", JSONArray().put(JSONObject()
                            .put("user", session.username)
                            .put("pass", session.password)))
                        .put("udp", false)),
            )
            rules.put(JSONObject()
                .put("type", "field")
                .put("inboundTag", JSONArray().put(inboundTag))
                .put("outboundTag", node.tag))
        }

        return JSONObject()
            .put("log", JSONObject().put("loglevel", "warning"))
            .put("dns", firstNodeConfig.optJSONObject("dns") ?: JSONObject())
            .put("inbounds", inbounds)
            .put("outbounds", outbounds)
            .put("routing", JSONObject().put("domainStrategy", "AsIs").put("rules", rules))
    }

    private fun probeViaOutbound(credentials: LocalProxyCredentials, method: PingMethod): ProbeSample {
        val startedAt = SystemClock.elapsedRealtime()
        val raw = Socket()
        var proxyTunnelEstablished = false
        try {
            raw.connect(InetSocketAddress("127.0.0.1", credentials.port), CONNECT_TIMEOUT_MS)
            raw.soTimeout = SOCKET_TIMEOUT_MS
            val input = raw.getInputStream()
            val output = raw.getOutputStream()

            // SOCKS5 username/password authentication; credentials are fresh per scan.
            output.write(byteArrayOf(0x05, 0x01, 0x02))
            output.flush()
            val greeting = readExact(input, 2)
            check(greeting[0] == 0x05.toByte() && greeting[1] == 0x02.toByte()) {
                "Локальный SOCKS endpoint отклонил метод аутентификации"
            }

            val user = credentials.username.toByteArray(Charsets.UTF_8)
            val pass = credentials.password.toByteArray(Charsets.UTF_8)
            output.write(byteArrayOf(0x01, user.size.toByte()))
            output.write(user)
            output.write(pass.size)
            output.write(pass)
            output.flush()
            val auth = readExact(input, 2)
            check(auth[0] == 0x01.toByte() && auth[1] == 0x00.toByte()) {
                "Локальная SOCKS-аутентификация не пройдена"
            }

            val hostBytes = PROBE_HOST.toByteArray(Charsets.US_ASCII)
            output.write(byteArrayOf(0x05, 0x01, 0x00, 0x03, hostBytes.size.toByte()))
            output.write(hostBytes)
            output.write(byteArrayOf(0x01, 0xBB.toByte())) // TCP/443
            output.flush()
            requireSocksConnectReply(input)
            proxyTunnelEstablished = true

            if (method == PingMethod.TCP_CONNECT) {
                return ProbeSample(true, (SystemClock.elapsedRealtime() - startedAt).coerceAtLeast(0L), null)
            }

            val tls = (SSLSocketFactory.getDefault() as SSLSocketFactory)
                .createSocket(raw, PROBE_HOST, 443, true) as SSLSocket
            tls.soTimeout = SOCKET_TIMEOUT_MS
            tls.sslParameters = tls.sslParameters.apply {
                endpointIdentificationAlgorithm = "HTTPS"
                serverNames = listOf(SNIHostName(PROBE_HOST))
            }
            tls.startHandshake()
            val request = buildString {
                append("${if (method == PingMethod.HTTP_GET) "GET" else "HEAD"} $PROBE_PATH HTTP/1.1\r\n")
                append("Host: $PROBE_HOST\r\n")
                append("Connection: close\r\n")
                append("Cache-Control: no-cache, no-store\r\n")
                if (method == PingMethod.HTTP_GET) append("Range: bytes=0-0\r\n")
                append("User-Agent: DROP-OFF-Observatory\r\n\r\n")
            }
            tls.getOutputStream().write(request.toByteArray(Charsets.US_ASCII))
            tls.getOutputStream().flush()
            val statusLine = BufferedReader(InputStreamReader(tls.getInputStream(), Charsets.US_ASCII))
                .readLine()?.take(256) ?: error("HTTP endpoint не вернул status line")
            val statusCode = statusLine.split(' ').getOrNull(1)?.toIntOrNull()
                ?: error("Некорректный HTTP status line")
            check(statusCode in 100..599) { "HTTP probe вернул некорректный статус $statusCode" }
            return ProbeSample(true, (SystemClock.elapsedRealtime() - startedAt).coerceAtLeast(0L), null)
        } catch (error: Exception) {
            val detail = error.message?.take(160) ?: error.javaClass.simpleName
            return if (proxyTunnelEstablished) {
                ProbeSample(true, (SystemClock.elapsedRealtime() - startedAt).coerceAtLeast(0L), "Proxy tunnel established; probe target failed: $detail")
            } else {
                ProbeSample(false, null, detail)
            }
        } finally {
            runCatching { raw.close() }
        }
    }

    private fun probeIcmp(node: ProxyNode): ProbeSample {
        return try {
            val addresses = InetAddress.getAllByName(node.address)
            val startedAt = SystemClock.elapsedRealtime()
            val reachable = addresses.any { it.isReachable(ICMP_TIMEOUT_MS) }
            val elapsed = (SystemClock.elapsedRealtime() - startedAt).coerceAtLeast(0L)
            if (reachable) ProbeSample(true, elapsed, null)
            else ProbeSample(false, null, "Нет ICMP/system-reachability ответа; узел может фильтровать echo")
        } catch (error: Exception) {
            ProbeSample(false, null, error.message?.take(160) ?: "ICMP probe failed")
        }
    }

    private fun requireSocksConnectReply(input: InputStream) {
        val reply = readExact(input, 4)
        check(reply[0] == 0x05.toByte()) { "Некорректный SOCKS5 response" }
        check(reply[1] == 0x00.toByte()) { "Proxy outbound не установил TCP CONNECT (code ${reply[1].toInt() and 0xFF})" }
        when (reply[3].toInt() and 0xFF) {
            0x01 -> readExact(input, 6)
            0x03 -> readExact(input, (input.read().takeIf { it >= 0 } ?: error("Incomplete SOCKS domain reply")) + 2)
            0x04 -> readExact(input, 18)
            else -> error("Unknown SOCKS5 address type")
        }
    }

    private fun readExact(input: InputStream, count: Int): ByteArray {
        require(count in 1..260) { "Invalid SOCKS response length" }
        val result = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val read = input.read(result, offset, count - offset)
            if (read < 0) throw java.io.EOFException("Incomplete SOCKS response")
            offset += read
        }
        return result
    }

    private fun runParallel(nodes: List<ProxyNode>, action: (ProxyNode) -> ProbeSample): List<Pair<String, ProbeSample>> {
        if (nodes.isEmpty()) return emptyList()
        val threadFactory = java.util.concurrent.ThreadFactory { task ->
            Thread(task, "dropoff-observatory").apply { isDaemon = true }
        }
        val executor = Executors.newFixedThreadPool(minOf(MAX_PARALLEL_PROBES, nodes.size), threadFactory)
        return try {
            val futures = nodes.map { node ->
                node.tag to executor.submit(Callable { action(node) })
            }
            // One deadline for the entire parallel round. A slow first future must not
            // multiply the timeout by the number of remaining nodes.
            val deadlineNanos = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(FUTURE_TIMEOUT_MS)
            futures.map { (tag, future) ->
                val result = try {
                    val remainingNanos = deadlineNanos - System.nanoTime()
                    if (remainingNanos <= 0L) throw java.util.concurrent.TimeoutException("Observatory round deadline exceeded")
                    future.get(remainingNanos, TimeUnit.NANOSECONDS)
                } catch (error: Exception) {
                    future.cancel(true)
                    ProbeSample(false, null, error.message?.take(120) ?: "Probe worker timeout")
                }
                tag to result
            }
        } finally {
            executor.shutdownNow()
            try {
                executor.awaitTermination(1, TimeUnit.SECONDS)
            } catch (interrupted: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }

    private fun aggregate(
        groupId: String,
        nodeTag: String,
        method: PingMethod,
        samples: List<ProbeSample>,
        checkedAt: Long,
    ): NodeProbeResult {
        val delays = samples.filter { it.success }.mapNotNull { it.delayMs }
        val sorted = delays.sorted()
        val median = when {
            sorted.isEmpty() -> null
            sorted.size % 2 == 1 -> sorted[sorted.size / 2]
            else -> ((sorted[sorted.size / 2 - 1] + sorted[sorted.size / 2]) / 2.0).roundToLong()
        }
        val jitter = if (delays.size < 2) null else {
            delays.zipWithNext { left, right -> abs(right - left) }.average().roundToLong()
        }
        val loss = if (samples.isEmpty()) 100 else ((samples.size - delays.size) * 100.0 / samples.size).roundToLong().toInt()
        return NodeProbeResult(
            groupId = groupId,
            nodeTag = nodeTag,
            method = method,
            successSamples = delays.size,
            totalSamples = samples.size,
            minLatencyMs = sorted.firstOrNull(),
            medianLatencyMs = median,
            averageLatencyMs = delays.takeIf { it.isNotEmpty() }?.average()?.roundToLong(),
            jitterMs = jitter,
            packetLossPercent = loss,
            checkedAtEpochMs = checkedAt,
            error = samples.lastOrNull { !it.success }?.error,
        )
    }

    private data class ProbeSample(val success: Boolean, val delayMs: Long?, val error: String?)

    private companion object {
        const val PROBE_HOST = "www.gstatic.com"
        const val PROBE_PATH = "/generate_204"
        const val CONNECT_TIMEOUT_MS = 4_000
        const val SOCKET_TIMEOUT_MS = 5_000
        const val ICMP_TIMEOUT_MS = 1_500
        const val FUTURE_TIMEOUT_MS = 8_000L
        const val MAX_NODES_PER_ENGINE = 24
        const val MAX_PARALLEL_PROBES = 8
    }
}
