package digital.dropoff.mobile.tor

import java.net.Inet6Address
import java.net.InetAddress
import java.net.URI

/** Routing topology selected by the user. */
enum class TorConnectionMode {
    DISABLED,
    TOR_DIRECT,
    PROXY_TO_TOR,
    TOR_TO_PROXY,
}

/** Tor entry transport. PTs are client-side transports, not standalone proxy protocols. */
enum class TorTransportMode(val protocol: String?, val requiresHelper: Boolean) {
    DIRECT(null, false),
    BRIDGE(null, false),
    OBFS4("obfs4", true),
    SNOWFLAKE("snowflake", true),
    WEBTUNNEL("webtunnel", true),
}

/** Strict parser for Tor bridge lines. Unknown transports and parameters are rejected. */
object TorBridgePolicy {
    const val MAX_BRIDGES = 32
    const val MAX_INPUT_CHARS = 8_192
    private val IPV4 = Regex("^(?:[0-9]{1,3}\\.){3}[0-9]{1,3}$")
    private val FINGERPRINT = Regex("^[0-9a-fA-F]{40}$")
    private val HOSTNAME = Regex("(?i)^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
    private val CERT = Regex("^[A-Za-z0-9_+/=-]{24,512}$")

    /** Backward-compatible vanilla bridge parser. */
    fun normalize(raw: String): List<String> = normalize(raw, TorTransportMode.BRIDGE)

    fun normalize(raw: String, transport: TorTransportMode): List<String> {
        require(raw.length <= MAX_INPUT_CHARS) { "Tor bridge input exceeds $MAX_INPUT_CHARS characters" }
        val lines = raw.lineSequence()
            .map { it.substringBefore('#').trim() }
            .filter(String::isNotEmpty)
            .distinct()
            .toList()
        require(lines.size <= MAX_BRIDGES) { "Разрешено не более $MAX_BRIDGES Tor bridges" }
        if (transport == TorTransportMode.DIRECT) {
            require(lines.isEmpty()) { "Для Direct режима bridge-строки не нужны" }
            return emptyList()
        }
        if (transport == TorTransportMode.SNOWFLAKE && lines.isEmpty()) return emptyList()
        require(lines.isNotEmpty()) { "Для выбранного bridge-транспорта требуется хотя бы одна bridge-строка" }
        return lines.map { normalizeLine(it, transport) }
    }

    private fun normalizeLine(rawLine: String, expected: TorTransportMode): String {
        val line = rawLine.replace(Regex("^Bridge\\s+", RegexOption.IGNORE_CASE), "")
        val parts = line.split(Regex("\\s+")).filter(String::isNotBlank)
        val isPt = expected.protocol != null
        val offset = if (isPt) 1 else 0
        if (isPt) require(parts.firstOrNull() == expected.protocol) {
            "Ожидается bridge-протокол ${expected.protocol}; получено: ${parts.firstOrNull() ?: "пусто"}"
        } else {
            require(parts.firstOrNull() !in setOf("obfs4", "snowflake", "webtunnel")) {
                "Тип bridge не совпадает с выбранным Vanilla Bridge"
            }
        }
        require(parts.size >= offset + 2) { "Bridge должен содержать endpoint и 40-символьный fingerprint" }
        val endpoint = parseEndpoint(parts[offset])
        val fingerprint = parts[offset + 1].removePrefix("$")
        require(FINGERPRINT.matches(fingerprint)) { "Bridge fingerprint должен содержать 40 hex-символов" }
        validateHost(endpoint.first, allowHostname = expected == TorTransportMode.WEBTUNNEL)
        val params = parts.drop(offset + 2)
        if (!isPt) require(params.isEmpty()) { "Vanilla Bridge не принимает PT-параметры" }
        val normalizedParams = when (expected) {
            TorTransportMode.OBFS4 -> {
                val values = parseParams(params, setOf("cert", "iat-mode"))
                val cert = values["cert"] ?: throw IllegalArgumentException("obfs4 bridge requires cert=")
                require(CERT.matches(cert)) { "Некорректный obfs4 cert" }
                val iat = values["iat-mode"] ?: throw IllegalArgumentException("obfs4 bridge requires iat-mode=")
                require(iat == "0" || iat == "1") { "obfs4 iat-mode должен быть 0 или 1" }
                listOf("cert=$cert", "iat-mode=$iat")
            }
            TorTransportMode.WEBTUNNEL -> {
                val values = parseParams(params, setOf("url", "ver"))
                val url = values["url"] ?: throw IllegalArgumentException("WebTunnel bridge requires url=")
                val version = values["ver"] ?: throw IllegalArgumentException("WebTunnel bridge requires ver=")
                require(version == "0.0.1") { "Неподдерживаемая версия WebTunnel: $version" }
                validateHttpsUrl(url)
                listOf("url=$url", "ver=$version")
            }
            TorTransportMode.SNOWFLAKE -> {
                val values = parseParams(params, setOf("fingerprint", "url", "front", "fronts", "ice", "utls-imitate"))
                require(values["fingerprint"]?.equals(fingerprint, ignoreCase = true) == true) { "Snowflake fingerprint parameter must match bridge fingerprint" }
                val url = values["url"] ?: throw IllegalArgumentException("Snowflake bridge requires url=")
                validateHttpsUrl(url)
                require(!(values.containsKey("front") && values.containsKey("fronts"))) { "Use either front= or fronts=, not both" }
                val frontKey = if (values.containsKey("fronts")) "fronts" else "front"
                val frontValue = values[frontKey] ?: throw IllegalArgumentException("Snowflake bridge requires front= or fronts=")
                val frontDomains = frontValue.split(',')
                require(frontDomains.isNotEmpty() && frontDomains.size <= 16 && frontDomains.all { HOSTNAME.matches(it) }) {
                    "Snowflake front/fronts must be a comma-separated list of valid hostnames"
                }
                val iceValue = values["ice"] ?: throw IllegalArgumentException("Snowflake bridge requires ice= STUN servers")
                val iceServers = iceValue.split(',')
                require(iceServers.isNotEmpty() && iceServers.size <= 32 && iceServers.all { server ->
                    val match = Regex("(?i)^stun:([^,\\s]+):([0-9]{1,5})$").matchEntire(server)
                    match != null && match.groupValues[2].toIntOrNull()?.let { it in 1..65535 } == true
                }) { "Snowflake ice= must contain comma-separated stun:HOST:PORT endpoints" }
                values.entries.map { (key, value) -> "$key=$value" }
            }
            else -> emptyList()
        }
        val endpointText = formatEndpoint(endpoint.first, endpoint.second)
        val ptPrefix = expected.protocol?.let { "$it " }.orEmpty()
        val suffix = normalizedParams.joinToString(" ").let { if (it.isBlank()) "" else " $it" }
        return "Bridge $ptPrefix$endpointText \$${fingerprint.uppercase()}$suffix"
    }

    private fun parseParams(tokens: List<String>, allowed: Set<String>): Map<String, String> {
        val result = linkedMapOf<String, String>()
        tokens.forEach { token ->
            val index = token.indexOf('=')
            require(index in 1 until token.lastIndex) { "Некорректный параметр bridge: $token" }
            val key = token.substring(0, index)
            val value = token.substring(index + 1)
            require(key in allowed) { "Неизвестный параметр bridge: $key" }
            require(result.put(key, value) == null) { "Дублирующийся параметр bridge: $key" }
            require(value.none { it.isWhitespace() || it == '\n' || it == '\r' }) { "Пробел в значении bridge-параметра" }
        }
        return result
    }

    private fun validateHttpsUrl(value: String) {
        val uri = runCatching { URI(value) }.getOrElse { throw IllegalArgumentException("Некорректный HTTPS URL bridge") }
        require(uri.scheme.equals("https", true) && !uri.host.isNullOrBlank() && uri.userInfo == null && uri.fragment == null) {
            "Bridge URL должен быть HTTPS без userinfo и fragment"
        }
    }

    private fun parseEndpoint(value: String): Pair<String, Int> {
        val host: String
        val portText: String
        if (value.startsWith("[")) {
            val close = value.indexOf(']')
            require(close > 1 && value.getOrNull(close + 1) == ':') { "Некорректный IPv6 bridge endpoint" }
            host = value.substring(1, close)
            portText = value.substring(close + 2)
        } else {
            val index = value.lastIndexOf(':')
            require(index > 0) { "Bridge endpoint должен быть HOST:PORT" }
            host = value.substring(0, index)
            portText = value.substring(index + 1)
        }
        require(host.isNotBlank() && !host.contains('%')) { "Некорректный bridge host" }
        val port = portText.toIntOrNull()
        require(port != null && port in 1..65535) { "Некорректный Tor bridge port" }
        return host to port
    }

    private fun validateHost(host: String, allowHostname: Boolean) {
        val isIp = when {
            IPV4.matches(host) -> host.split('.').all { part ->
                part.length <= 3 && (part == "0" || !part.startsWith('0')) && part.toIntOrNull()?.let { it in 0..255 } == true
            }
            host.contains(':') -> runCatching { InetAddress.getByName(host) is Inet6Address }.getOrDefault(false)
            else -> false
        }
        require(isIp || (allowHostname && HOSTNAME.matches(host))) {
            if (allowHostname) "Некорректный WebTunnel bridge host" else "Bridge должен использовать IP literal; hostname запрещён для этого транспорта"
        }
    }

    private fun formatEndpoint(host: String, port: Int): String = "${if (host.contains(':')) "[$host]" else host}:$port"
}

data class TorSettings(
    val enabled: Boolean = false,
    val mode: TorConnectionMode = TorConnectionMode.TOR_DIRECT,
    val transport: TorTransportMode = TorTransportMode.DIRECT,
    val bridgesText: String = "",
    val socksPort: Int = 9150,
    val underlaySocksPort: Int = DEFAULT_UNDERLAY_SOCKS_PORT,
) {
    companion object {
        /** Dedicated loopback port; avoids common proxy defaults such as 10808. */
        const val DEFAULT_UNDERLAY_SOCKS_PORT = 18080
        const val LEGACY_UNDERLAY_SOCKS_PORT = 10808
        const val SNOWFLAKE_DEFAULTS_UPDATED = "2026-04-14"
        /** Tor Project's built-in Snowflake bridge configuration, as published in the Tor Browser build tree. */
        val SNOWFLAKE_DEFAULT_BRIDGES = listOf(
            "snowflake 192.0.2.3:80 2B280B23E1107BB62ABFC40DDCC8824814F80A72 fingerprint=2B280B23E1107BB62ABFC40DDCC8824814F80A72 url=https://1098762253.rsc.cdn77.org/ fronts=app.datapacket.com,www.datapacket.com ice=stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,stun:stun.voipgate.com:3478,stun:stun.mixvoip.com:3478,stun:stun.telnyx.com:3478,stun:stun.hot-chilli.net:3478,stun:stun.fitauto.ru:3478,stun:stun.m-online.net:3478 utls-imitate=hellorandomizedalpn",
            "snowflake 192.0.2.4:80 8838024498816A039FCBBAB14E6F40A0843051FA fingerprint=8838024498816A039FCBBAB14E6F40A0843051FA url=https://1098762253.rsc.cdn77.org/ fronts=app.datapacket.com,www.datapacket.com ice=stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,stun:stun.voipgate.com:3478,stun:stun.mixvoip.com:3478,stun:stun.telnyx.com:3478,stun:stun.hot-chilli.net:3478,stun:stun.fitauto.ru:3478,stun:stun.m-online.net:3478 utls-imitate=hellorandomizedalpn",
        )

        /** Validates the one-session, authenticated loopback SOCKS URI passed via Arti CLI -o. */
        fun validateOutboundProxyUri(value: String): String {
            val match = Regex("^socks5://([A-Za-z0-9_-]{20,64}):([A-Za-z0-9_-]{20,64})@127\\.0\\.0\\.1:([0-9]{1,5})$").matchEntire(value)
                ?: throw IllegalArgumentException("Arti proxy-underlay must use authenticated SOCKS5 on 127.0.0.1")
            val port = match.groupValues[3].toIntOrNull()
            require(port != null && port in 1024..65535) { "Invalid Arti proxy-underlay port" }
            return value
        }
    }

    fun normalizedBridges(): List<String> = when (transport) {
        TorTransportMode.SNOWFLAKE -> if (bridgesText.isBlank()) SNOWFLAKE_DEFAULT_BRIDGES.map { "Bridge $it" }
        else TorBridgePolicy.normalize(bridgesText, transport)
        else -> TorBridgePolicy.normalize(bridgesText, transport)
    }

    fun validated(): TorSettings {
        require(socksPort in 1024..65535) { "Tor SOCKS port должен быть в диапазоне 1024..65535" }
        require(underlaySocksPort in 1024..65535 && underlaySocksPort != socksPort) { "Некорректный порт proxy-underlay" }
        when (transport) {
            TorTransportMode.DIRECT -> require(bridgesText.isBlank()) { "Очисти bridge-строки для Tor Direct" }
            TorTransportMode.BRIDGE, TorTransportMode.OBFS4, TorTransportMode.WEBTUNNEL -> TorBridgePolicy.normalize(bridgesText, transport)
            TorTransportMode.SNOWFLAKE -> if (bridgesText.isNotBlank()) TorBridgePolicy.normalize(bridgesText, transport)
        }
        return this
    }

    fun toArtiToml(stateDir: String, cacheDir: String, lyrebirdPath: String? = null): String {
        validated()
        if (transport.requiresHelper) require(!lyrebirdPath.isNullOrBlank()) { "Selected Tor PT requires the bundled Lyrebird ARM64 helper" }
        val bridges = normalizedBridges()
        return buildString {
            appendLine("[application]")
            appendLine("allow_running_as_root = false")
            appendLine("permit_debugging = false")
            appendLine("watch_configuration = false")
            appendLine()
            appendLine("[proxy]")
            // Arti's SOCKS listener is consumed only by our in-process Xray core.
            appendLine("socks_listen = \"127.0.0.1:$socksPort\"")
            appendLine("dns_listen = 0")
            appendLine()
            appendLine("[logging]")
            appendLine("console = \"warn\"")
            appendLine("log_sensitive_information = false")
            appendLine()
            appendLine("[storage]")
            appendLine("state_dir = ${tomlString(stateDir)}")
            appendLine("cache_dir = ${tomlString(cacheDir)}")
            appendLine()
            appendLine("[bridges]")
            appendLine("enabled = ${bridges.isNotEmpty()}")
            append("bridges = [")
            append(bridges.joinToString(", ") { tomlString(it) })
            appendLine("]")
            if (transport.requiresHelper) {
                appendLine()
                appendLine("[[bridges.transports]]")
                appendLine("protocols = [\"obfs4\", \"snowflake\", \"webtunnel\"]")
                appendLine("path = ${tomlString(requireNotNull(lyrebirdPath))}")
                appendLine("arguments = []")
                appendLine("run_on_startup = false")
            }
        }
    }

    private fun tomlString(value: String): String = "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r") + "\""
}
