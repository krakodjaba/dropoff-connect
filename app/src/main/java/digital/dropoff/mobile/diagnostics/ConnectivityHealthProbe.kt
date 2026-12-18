package digital.dropoff.mobile.diagnostics

import android.net.Network
import digital.dropoff.mobile.security.LocalProxyCredentials
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.HttpsURLConnection

/**
 * Separates physical underlay reachability from actual Xray egress.
 * Underlay is bound to the exact Android Network selected by VpnService.
 * Proxy egress is checked through a session-only authenticated loopback SOCKS5
 * inbound routed to the configured exit outbound (including Tor topologies).
 */
class ConnectivityHealthProbe {
    enum class Status { HEALTHY, INTERNET_UNAVAILABLE, PROXY_UNREACHABLE }
    data class Result(
        val status: Status,
        val underlayReachable: Boolean,
        val proxyReachable: Boolean,
        val latencyMs: Long?,
        val checkedAtEpochMs: Long,
    ) {
        val summary: String get() = when (status) {
            Status.HEALTHY -> if (underlayReachable) "Прокси и интернет доступны" else "Прокси доступен · underlay не подтверждён"
            Status.INTERNET_UNAVAILABLE -> "Нет доступа к интернету"
            Status.PROXY_UNREACHABLE -> "Интернет есть · прокси не отвечает"
        }
    }

    fun check(underlayNetwork: Network?, proxyCredentials: LocalProxyCredentials): Result {
        val underlay = underlayNetwork?.let { probeUnderlay(it) } ?: false
        val started = android.os.SystemClock.elapsedRealtime()
        val proxy = probeViaSocks(proxyCredentials, "HEAD") || probeViaSocks(proxyCredentials, "GET")
        val latency = if (proxy) (android.os.SystemClock.elapsedRealtime() - started).coerceAtLeast(0L) else null
        val status = when {
            proxy -> Status.HEALTHY
            underlay -> Status.PROXY_UNREACHABLE
            else -> Status.INTERNET_UNAVAILABLE
        }
        return Result(status, underlay, proxy, latency, System.currentTimeMillis())
    }

    private fun probeUnderlay(network: Network): Boolean {
        val connection = try {
            URI(PROBE_URL).toURL().let { network.openConnection(it) as? HttpsURLConnection } ?: return false
        } catch (_: Exception) { return false }
        return try {
            connection.connectTimeout = TIMEOUT_MS
            connection.readTimeout = TIMEOUT_MS
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.requestMethod = "HEAD"
            connection.setRequestProperty("Cache-Control", "no-cache, no-store")
            connection.setRequestProperty("User-Agent", USER_AGENT)
            connection.responseCode == 204
        } catch (_: Exception) {
            false
        } finally {
            connection.disconnect()
        }
    }

    private fun probeViaSocks(credentials: LocalProxyCredentials, method: String): Boolean {
        val raw = Socket()
        try {
            raw.connect(InetSocketAddress("127.0.0.1", credentials.port), TIMEOUT_MS)
            raw.soTimeout = TIMEOUT_MS
            val output = raw.getOutputStream()
            val input = raw.getInputStream()

            // SOCKS5 greeting: username/password authentication only.
            output.write(byteArrayOf(0x05, 0x01, 0x02))
            output.flush()
            val greeting = readExact(input, 2)
            if (greeting[0] != 0x05.toByte() || greeting[1] != 0x02.toByte()) return false

            val user = credentials.username.toByteArray(Charsets.UTF_8)
            val pass = credentials.password.toByteArray(Charsets.UTF_8)
            if (user.size !in 1..255 || pass.size !in 1..255) return false
            output.write(byteArrayOf(0x01, user.size.toByte()))
            output.write(user)
            output.write(pass.size)
            output.write(pass)
            output.flush()
            val auth = readExact(input, 2)
            if (auth[0] != 0x01.toByte() || auth[1] != 0x00.toByte()) return false

            val hostBytes = PROBE_HOST.toByteArray(Charsets.US_ASCII)
            output.write(byteArrayOf(0x05, 0x01, 0x00, 0x03, hostBytes.size.toByte()))
            output.write(hostBytes)
            output.write(byteArrayOf(0x01, 0xBB.toByte())) // TCP/443
            output.flush()
            val reply = readExact(input, 4)
            if (reply[0] != 0x05.toByte() || reply[1] != 0x00.toByte()) return false
            when (reply[3].toInt() and 0xFF) {
                0x01 -> readExact(input, 4 + 2)
                0x03 -> readExact(input, (input.read().takeIf { it >= 0 } ?: return false) + 2)
                0x04 -> readExact(input, 16 + 2)
                else -> return false
            }

            val tls = ((SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(raw, PROBE_HOST, 443, true) as SSLSocket)
            tls.soTimeout = TIMEOUT_MS
            tls.sslParameters = tls.sslParameters.apply {
                endpointIdentificationAlgorithm = "HTTPS"
                serverNames = listOf(SNIHostName(PROBE_HOST))
            }
            tls.startHandshake()
            val request = buildString {
                append("$method $PROBE_PATH HTTP/1.1\r\n")
                append("Host: $PROBE_HOST\r\n")
                append("Connection: close\r\n")
                append("Cache-Control: no-cache, no-store\r\n")
                if (method == "GET") append("Range: bytes=0-0\r\n")
                append("User-Agent: $USER_AGENT\r\n\r\n")
            }
            tls.getOutputStream().write(request.toByteArray(Charsets.US_ASCII))
            tls.getOutputStream().flush()
            val reader = BufferedReader(InputStreamReader(tls.getInputStream(), Charsets.US_ASCII))
            val statusLine = reader.readLine()?.take(256) ?: return false
            return statusLine.split(' ').getOrNull(1)?.toIntOrNull() == 204
        } catch (_: Exception) {
            return false
        } finally {
            runCatching { raw.close() }
        }
    }

    private fun readExact(input: java.io.InputStream, count: Int): ByteArray {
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

    private companion object {
        const val PROBE_HOST = "www.gstatic.com"
        const val PROBE_PATH = "/generate_204"
        const val TIMEOUT_MS = 4_000
        const val USER_AGENT = "DROP-OFF-Connectivity-Check"
        const val PROBE_URL = "https://www.gstatic.com/generate_204"
    }
}
