package digital.dropoff.mobile.privacy

import java.net.InetAddress
import java.net.URI

/** DNS presets avoid system bootstrap lookups via IP-literal endpoints or Xray hosts pinning. */
enum class DnsProvider {
    CLOUDFLARE,
    GOOGLE,
    QUAD9,
    CUSTOM;

    companion object {
        fun fromStored(value: String?): DnsProvider =
            entries.firstOrNull { it.name == value } ?: CLOUDFLARE
    }
}

data class DnsSettings(
    val provider: DnsProvider = DnsProvider.CLOUDFLARE,
    val customDohUrl: String = "",
) {
    val dohUrl: String
        get() = when (provider) {
            DnsProvider.CLOUDFLARE -> "https://1.1.1.1/dns-query"
            DnsProvider.GOOGLE -> "https://dns.google/dns-query"
            DnsProvider.QUAD9 -> "https://dns.quad9.net/dns-query"
            DnsProvider.CUSTOM -> customDohUrl.trim()
        }

    val bootstrapResolver: String
        get() = when (provider) {
            DnsProvider.CLOUDFLARE, DnsProvider.CUSTOM -> "1.1.1.1:53"
            DnsProvider.GOOGLE -> "8.8.8.8:53"
            DnsProvider.QUAD9 -> "9.9.9.9:53"
        }

    fun validate(): DnsSettings {
        if (provider == DnsProvider.CUSTOM) validateCustomDoh(customDohUrl)
        return this
    }

    companion object {
        fun validateCustomDoh(raw: String) {
            require(raw.length in 12..512) { "Custom DoH URL имеет недопустимую длину" }
            val uri = runCatching { URI(raw.trim()) }.getOrElse {
                throw IllegalArgumentException("Некорректный Custom DoH URL")
            }
            require(uri.scheme?.equals("https", true) == true) { "Custom DNS должен использовать HTTPS" }
            require(uri.userInfo == null && uri.host != null && uri.fragment == null) {
                "Custom DoH URL не должен содержать credentials или fragment"
            }
            require(isIpLiteral(uri.host!!)) {
                "Для защиты bootstrap DNS используй IP-адрес в Custom DoH URL, а не hostname"
            }
            require(uri.port == -1 || uri.port in 1..65535) { "Некорректный порт Custom DoH" }
        }

        private fun isIpLiteral(rawHost: String): Boolean {
            val host = rawHost.removePrefix("[").removeSuffix("]")
            if (host.contains(':')) {
                // Scoped IPv6 values are interface-local and unsuitable as a portable DoH endpoint.
                if ('%' in host) return false
                // A colon forces Java's literal-address parser; this does not perform DNS lookup.
                return runCatching { InetAddress.getByName(host).address.size == 16 }.getOrDefault(false)
            }
            val parts = host.split('.')
            return parts.size == 4 && parts.all { part ->
                part.isNotEmpty() && part.all { it.isDigit() } && part.toIntOrNull()?.let { it in 0..255 } == true
            }
        }
    }
}

object TrackerDomainPolicy {
    const val MAX_DOMAINS = 1500

    val DEFAULT_DOMAINS: List<String> = listOf(
        "adservice.google.com",
        "doubleclick.net",
        "googlesyndication.com",
        "google-analytics.com",
        "googletagmanager.com",
        "connect.facebook.net",
        "pixel.facebook.com",
        "analytics.facebook.com",
        "analytics.twitter.com",
        "ads-twitter.com",
        "analytics.tiktok.com",
        "bat.bing.com",
        "clarity.ms",
        "hotjar.com",
        "static.hotjar.com",
        "script.hotjar.com",
        "segment.io",
        "api.segment.io",
        "mixpanel.com",
        "api.mixpanel.com",
        "amplitude.com",
        "api.amplitude.com",
        "scorecardresearch.com",
        "quantserve.com",
        "demdex.net",
        "adform.net",
        "criteo.com",
        "taboola.com",
        "outbrain.com",
        "adroll.com",
        "branch.io",
        "appsflyer.com",
        "adjust.com",
    )

    /** Accepts one DNS hostname per line; comments start with #. Wildcards and regex are rejected. */
    fun normalize(raw: String): List<String> {
        val values = raw.lineSequence()
            .map { it.substringBefore('#').trim().trim('.').lowercase() }
            .filter(String::isNotEmpty)
            .map { host ->
                require(host.length <= 253 && DOMAIN_PATTERN.matches(host)) {
                    "Некорректный домен в tracker list: ${host.take(80)}"
                }
                host
            }
            .distinct()
            .toList()
        require(values.size <= MAX_DOMAINS) { "Tracker list ограничен $MAX_DOMAINS доменами" }
        return values
    }

    fun toMultiline(domains: Collection<String>): String = domains.joinToString("\n")

    private val DOMAIN_PATTERN = Regex(
        "^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$",
    )
}

fun DnsSettings.toJson(): String = """{"provider":"${provider.name}","customDohUrl":${org.json.JSONObject.quote(customDohUrl)}}"""

fun dnsSettingsFromJson(raw: String?): DnsSettings = runCatching {
    val json = org.json.JSONObject(raw ?: "{}")
    DnsSettings(
        provider = DnsProvider.fromStored(json.optString("provider")),
        customDohUrl = json.optString("customDohUrl"),
    )
}.getOrDefault(DnsSettings())
