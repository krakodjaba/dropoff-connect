package digital.dropoff.mobile.routing

import java.net.Inet6Address
import java.net.InetAddress

/** Validated Xray field-rule model. */
data class AdvancedRoutingRule(
    val kind: Kind,
    val matcher: String,
    val network: String? = null,
    val outboundTag: String,
) {
    enum class Kind {
        DOMAIN, DOMAIN_SUFFIX, DOMAIN_KEYWORD, DOMAIN_REGEX, GEOSITE,
        IP, GEOIP, SOURCE_IP, PORT, SOURCE_PORT, NETWORK, PROTOCOL, USER,
    }
}

object AdvancedRoutingPolicy {
    const val MAX_RULES = 100
    const val MAX_INPUT_CHARS = 16_384

    fun parse(raw: String, availableOutbounds: Set<String>): List<AdvancedRoutingRule> {
        require(raw.length <= MAX_INPUT_CHARS) { "Advanced routing input exceeds $MAX_INPUT_CHARS characters" }
        val lines = raw.lineSequence().map { it.substringBefore('#').trim() }.filter(String::isNotEmpty).toList()
        require(lines.size <= MAX_RULES) { "Advanced routing ограничен $MAX_RULES правилами" }
        return lines.mapIndexed { index, line ->
            val fields = line.split('|').map(String::trim)
            require(fields.size in 3..4) { "Строка ${index + 1}: неверное число полей" }
            val kind = runCatching { AdvancedRoutingRule.Kind.valueOf(fields[0].uppercase()) }
                .getOrElse { throw IllegalArgumentException("Строка ${index + 1}: неизвестный тип Xray rule") }
            val matcher = fields[1]
            val rule = when (kind) {
                AdvancedRoutingRule.Kind.DOMAIN -> {
                    require(fields.size == 3 && isDomain(matcher)) { "Строка ${index + 1}: некорректный domain" }
                    AdvancedRoutingRule(kind, matcher.lowercase(), outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.DOMAIN_SUFFIX -> {
                    require(fields.size == 3 && isDomain(matcher)) { "Строка ${index + 1}: некорректный domain suffix" }
                    AdvancedRoutingRule(kind, matcher.lowercase(), outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.DOMAIN_KEYWORD -> {
                    require(fields.size == 3 && matcher.isNotBlank() && matcher.length <= 253 && !matcher.any(Char::isWhitespace)) { "Строка ${index + 1}: некорректный domain keyword" }
                    AdvancedRoutingRule(kind, matcher, outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.DOMAIN_REGEX -> {
                    require(fields.size == 3 && matcher.length <= 256 && runCatching { Regex(matcher) }.isSuccess) { "Строка ${index + 1}: некорректный domain regex" }
                    AdvancedRoutingRule(kind, matcher, outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.GEOSITE -> {
                    require(fields.size == 3 && GEO_TOKEN.matches(matcher)) { "Строка ${index + 1}: некорректный geosite tag" }
                    AdvancedRoutingRule(kind, matcher.lowercase(), outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.IP, AdvancedRoutingRule.Kind.SOURCE_IP -> {
                    require(fields.size == 3 && isCidr(matcher)) { "Строка ${index + 1}: некорректный IP/CIDR" }
                    AdvancedRoutingRule(kind, matcher, outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.GEOIP -> {
                    require(fields.size == 3 && GEO_TOKEN.matches(matcher)) { "Строка ${index + 1}: некорректный geoip tag" }
                    AdvancedRoutingRule(kind, matcher.lowercase(), outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.PORT -> {
                    require(fields.size == 4 && validPortRange(matcher) && validNetwork(fields[2])) { "Строка ${index + 1}: PORT|port-or-range|tcp-or-udp|outbound" }
                    AdvancedRoutingRule(kind, matcher, fields[2].lowercase(), fields[3])
                }
                AdvancedRoutingRule.Kind.SOURCE_PORT -> {
                    require(fields.size == 3 && validPortRange(matcher)) { "Строка ${index + 1}: SOURCE_PORT|port-or-range|outbound" }
                    AdvancedRoutingRule(kind, matcher, outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.NETWORK -> {
                    require(fields.size == 3 && validNetwork(matcher)) { "Строка ${index + 1}: NETWORK|tcp-or-udp|outbound" }
                    AdvancedRoutingRule(kind, matcher.lowercase(), outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.PROTOCOL -> {
                    require(fields.size == 3 && matcher.lowercase() in SUPPORTED_PROTOCOLS) { "Строка ${index + 1}: unsupported Xray protocol matcher" }
                    AdvancedRoutingRule(kind, matcher.lowercase(), outboundTag = fields[2])
                }
                AdvancedRoutingRule.Kind.USER -> {
                    require(fields.size == 3 && USER.matches(matcher)) { "Строка ${index + 1}: некорректный user/email matcher" }
                    AdvancedRoutingRule(kind, matcher, outboundTag = fields[2])
                }
            }
            require(rule.outboundTag in availableOutbounds) { "Строка ${index + 1}: неизвестный outbound '${rule.outboundTag}'" }
            rule
        }
    }

    private fun isDomain(raw: String): Boolean = raw.length <= 253 && DOMAIN.matches(raw)
    private fun isCidr(raw: String): Boolean {
        val pieces = raw.split('/')
        if (pieces.size !in 1..2) return false
        val address = pieces[0]
        val parsed = when {
            IPV4.matches(address) -> address.split('.').all { part ->
                part.isNotEmpty() && (part == "0" || !part.startsWith('0')) && part.toIntOrNull()?.let { it in 0..255 } == true
            }
            address.contains(':') && !address.contains('%') -> runCatching { InetAddress.getByName(address) is Inet6Address }.getOrDefault(false)
            else -> false
        }
        if (!parsed) return false
        if (pieces.size == 1) return true
        val max = if (address.contains(':')) 128 else 32
        return pieces[1].toIntOrNull()?.let { it in 0..max } == true
    }
    private fun validPortRange(raw: String): Boolean {
        val values = raw.split('-')
        if (values.size !in 1..2) return false
        val first = values[0].toIntOrNull() ?: return false
        val last = values.getOrNull(1)?.toIntOrNull() ?: first
        return first in 1..65535 && last in first..65535
    }
    private fun validNetwork(raw: String): Boolean = raw.lowercase() in setOf("tcp", "udp", "tcp,udp", "udp,tcp")

    private val IPV4 = Regex("^(?:[0-9]{1,3}\\.){3}[0-9]{1,3}$")
    private val DOMAIN = Regex("^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$")
    private val GEO_TOKEN = Regex("^[a-zA-Z0-9._-]{1,96}$")
    private val USER = Regex("^[^\\s@]+@[^\\s@]+$")
    private val SUPPORTED_PROTOCOLS = setOf("http", "tls", "bittorrent", "quic", "dns", "stun")
}
