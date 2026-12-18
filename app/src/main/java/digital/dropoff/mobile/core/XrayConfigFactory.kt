package digital.dropoff.mobile.core

import digital.dropoff.mobile.data.ProxyNode
import digital.dropoff.mobile.connection.ConnectionProfile
import digital.dropoff.mobile.connection.ConnectionProfilePolicy
import digital.dropoff.mobile.privacy.DnsSettings
import digital.dropoff.mobile.privacy.TrackerDomainPolicy
import digital.dropoff.mobile.routing.AdvancedRoutingPolicy
import digital.dropoff.mobile.routing.AdvancedRoutingRule
import org.json.JSONArray
import org.json.JSONObject
import digital.dropoff.mobile.tor.TorConnectionMode
import digital.dropoff.mobile.tor.TorSettings
import digital.dropoff.mobile.security.LocalProxyCredentials
import digital.dropoff.mobile.security.LocalProxySecurityPolicy

/** Builds an Xray config for the externally established Android TUN FD. */
object XrayConfigFactory {
    const val TUN_TAG = "dropoff-tun"
    const val DIRECT_TAG = "dropoff-direct"
    const val BLOCK_TAG = "dropoff-block"
    const val DNS_TAG = "dropoff-dns"
    const val TOR_TAG = "dropoff-tor"
    const val HEALTH_PROBE_TAG = "dropoff-health-probe"
    const val METRICS_TAG = "dropoff-metrics"
    const val METRICS_PROBE_TAG = "dropoff-metrics-probe"
    const val TUN_DNS_ADDRESS = "10.77.0.2"
    const val MAX_CHAIN_HOPS = ProxyChainPolicy.MAX_HOPS

    fun create(
        nodes: List<ProxyNode>,
        selectedTag: String,
        chainTags: List<String> = emptyList(),
        dnsSettings: DnsSettings = DnsSettings(),
        trackerProtection: Boolean = false,
        trackerDomains: List<String> = TrackerDomainPolicy.DEFAULT_DOMAINS,
        torEnabled: Boolean = false,
        torSocksPort: Int = 9150,
        advancedRoutingText: String = "",
        connectionProfiles: Map<String, ConnectionProfile> = emptyMap(),
        sniffingRouteOnly: Boolean = true,
        torMode: TorConnectionMode = if (torEnabled) TorConnectionMode.TOR_DIRECT else TorConnectionMode.DISABLED,
        torUnderlayPort: Int = TorSettings.DEFAULT_UNDERLAY_SOCKS_PORT,
        torUnderlayCredentials: LocalProxyCredentials? = null,
        metricsPort: Int = LocalProxySecurityPolicy.allocateLoopbackPort(setOf(torSocksPort, torUnderlayPort)),
        metricsCredentials: LocalProxyCredentials = LocalProxySecurityPolicy.createSession(
            metricsPort,
            setOf(torSocksPort, torUnderlayPort),
        ),
        healthProbeCredentials: LocalProxyCredentials = LocalProxySecurityPolicy.createSession(
            setOf(torSocksPort, torUnderlayPort, metricsPort),
        ),
    ): JSONObject {
        require(nodes.isNotEmpty()) { "No proxy nodes are available" }
        require(nodes.all { it.tag.isNotBlank() }) { "Proxy node contains an empty tag" }
        require(nodes.none { it.tag in setOf(TUN_TAG, DIRECT_TAG, BLOCK_TAG, DNS_TAG, TOR_TAG, HEALTH_PROBE_TAG, METRICS_TAG, METRICS_PROBE_TAG) }) {
            "Imported node tag collides with a reserved DROP//OFF outbound tag"
        }
        val available = nodes.associateBy { it.tag }
        require(available.size == nodes.size) { "Duplicate proxy node tags are not allowed" }
        val effectiveChain = if (chainTags.isEmpty()) listOf(selectedTag) else chainTags
        validateChain(effectiveChain, available.keys)
        require(torSocksPort in 1024..65535) { "Invalid Tor SOCKS port" }
        require(metricsPort in 1024..65535) { "Invalid Xray metrics port" }
        require(metricsCredentials.port == metricsPort) { "Xray metrics credentials and inbound port do not match" }
        require(healthProbeCredentials.port in 1024..65535) { "Invalid health probe port" }
        val effectiveTorMode = if (!torEnabled) TorConnectionMode.DISABLED else torMode
        require(torUnderlayPort in 1024..65535 && torUnderlayPort != torSocksPort) { "Invalid Tor underlay port" }
        require(metricsPort != torSocksPort && metricsPort != torUnderlayPort &&
            healthProbeCredentials.port != torSocksPort && healthProbeCredentials.port != torUnderlayPort &&
            healthProbeCredentials.port != metricsPort &&
            metricsCredentials.port != healthProbeCredentials.port) {
            "Xray metrics and health probe ports must be distinct from Tor and underlay ports"
        }
        if (effectiveTorMode == TorConnectionMode.PROXY_TO_TOR) {
            require(effectiveChain.isNotEmpty()) { "Proxy → Tor requires at least one proxy node" }
            requireNotNull(torUnderlayCredentials) { "Proxy → Tor requires ephemeral authenticated local SOCKS credentials" }
            require(torUnderlayCredentials.port == torUnderlayPort) { "Local SOCKS credentials and underlay port do not match" }
        } else {
            require(torUnderlayCredentials == null) { "Local SOCKS credentials are only valid for Proxy → Tor" }
        }
        require(effectiveTorMode != TorConnectionMode.TOR_TO_PROXY || effectiveChain.isNotEmpty()) { "Tor → Proxy requires at least one proxy node" }
        dnsSettings.validate()
        val blockedDomains = if (trackerProtection) TrackerDomainPolicy.normalize(trackerDomains.joinToString("\n")) else emptyList()
        val used = available.keys.toMutableSet()
        val tunTag = uniqueInternalTag(TUN_TAG, used)
        val dnsTag = uniqueInternalTag(DNS_TAG, used)
        val dnsQueryTag = uniqueInternalTag("dropoff-dns-query", used)
        val directTag = uniqueInternalTag(DIRECT_TAG, used)
        val blockTag = uniqueInternalTag(BLOCK_TAG, used)
        val torTag = uniqueInternalTag(TOR_TAG, used)
        val selectedExitTag = if (effectiveTorMode == TorConnectionMode.TOR_DIRECT || effectiveTorMode == TorConnectionMode.PROXY_TO_TOR) torTag else effectiveChain.last()

        val outbounds = JSONArray()
        val chainSet = effectiveChain.toSet()
        val orderedTags = effectiveChain.asReversed() + nodes.map { it.tag }.filterNot { it in chainSet }
        orderedTags.forEach { tag ->
            val node = available.getValue(tag)
            val rawOutbound = connectionProfiles[ConnectionProfilePolicy.key(node)]?.let { ConnectionProfilePolicy.apply(node.outboundJson, it) } ?: node.outboundJson
            val outbound = JSONObject(rawOutbound).put("tag", node.tag)
            val chainIndex = effectiveChain.indexOf(tag)
            when {
                chainIndex > 0 -> applyDialerProxy(outbound, effectiveChain[chainIndex - 1])
                effectiveTorMode == TorConnectionMode.TOR_TO_PROXY -> applyDialerProxy(outbound, torTag)
                else -> clearDialerProxy(outbound)
            }
            outbounds.put(outbound)
        }
        if (effectiveTorMode != TorConnectionMode.DISABLED) {
            outbounds.put(JSONObject()
                .put("tag", torTag)
                .put("protocol", "socks")
                .put("settings", JSONObject().put("servers", JSONArray().put(
                    JSONObject().put("address", "127.0.0.1").put("port", torSocksPort),
                ))))
        }
        val dnsOutboundSettings = JSONObject().put("rules", JSONArray()
            .put(JSONObject().put("action", "hijack").put("qType", "1,28"))
            .put(JSONObject().put("action", "return").put("rCode", 0)))
        outbounds.put(JSONObject().put("tag", dnsTag).put("protocol", "dns").put("settings", dnsOutboundSettings))
        outbounds.put(JSONObject().put("tag", directTag).put("protocol", "freedom"))
        outbounds.put(JSONObject().put("tag", blockTag).put("protocol", "blackhole"))

        val dnsHosts = providerDnsHostMappings(dnsSettings)
        blockedDomains.forEach { domain -> dnsHosts.put("domain:$domain", "#5") }
        val dns = JSONObject()
            .put("servers", JSONArray().put(dnsSettings.dohUrl))
            .put("queryStrategy", "UseIP")
            .put("disableFallback", true)
            .put("tag", dnsQueryTag)
            .put("hosts", dnsHosts)

        val tunSettings = JSONObject()
            .put("name", "dropoff0")
            .put("mtu", 1500)
            .put("gateway", JSONArray().put("10.77.0.1/30").put("fd00:77:77::1/126"))
            .put("dns", JSONArray().put(TUN_DNS_ADDRESS))
        val inbounds = JSONArray().put(
            JSONObject()
                .put("tag", tunTag)
                .put("protocol", "tun")
                .put("settings", tunSettings)
                .put("sniffing", JSONObject()
                    .put("enabled", true)
                    .put("destOverride", JSONArray().put("http").put("tls").put("quic"))
                    .put("routeOnly", sniffingRouteOnly)),
        )

        if (effectiveTorMode == TorConnectionMode.PROXY_TO_TOR) {
            inbounds.put(JSONObject()
                .put("tag", "dropoff-arti-underlay")
                .put("listen", "127.0.0.1")
                .put("port", torUnderlayPort)
                .put("protocol", "socks")
                .put("settings", JSONObject()
                    .put("auth", "password")
                    .put("users", JSONArray().put(JSONObject()
                        .put("user", requireNotNull(torUnderlayCredentials).username)
                        .put("pass", torUnderlayCredentials.password)))
                    .put("udp", false)))
        }

        // Private health-probe listener: loopback-only, authenticated, and session-ephemeral.
        // It exists solely so the excluded DROP//OFF app can verify the actual Xray egress path.
        inbounds.put(JSONObject()
            .put("tag", HEALTH_PROBE_TAG)
            .put("listen", "127.0.0.1")
            .put("port", healthProbeCredentials.port)
            .put("protocol", "socks")
            .put("settings", JSONObject()
                .put("auth", "password")
                .put("users", JSONArray().put(JSONObject()
                    .put("user", healthProbeCredentials.username)
                    .put("pass", healthProbeCredentials.password)))
                .put("udp", false)))

        // Metrics are exposed only through a session-authenticated SOCKS inbound.
        // Xray's internal metrics outbound has no standalone TCP listener.
        inbounds.put(JSONObject()
            .put("tag", METRICS_PROBE_TAG)
            .put("listen", "127.0.0.1")
            .put("port", metricsCredentials.port)
            .put("protocol", "socks")
            .put("settings", JSONObject()
                .put("auth", "password")
                .put("users", JSONArray().put(JSONObject()
                    .put("user", metricsCredentials.username)
                    .put("pass", metricsCredentials.password)))
                .put("udp", false)))

        val routingRules = JSONArray()
        routingRules.put(JSONObject()
            .put("type", "field")
            .put("inboundTag", JSONArray().put(METRICS_PROBE_TAG))
            .put("port", "80")
            .put("network", "tcp")
            .put("outboundTag", METRICS_TAG))
        routingRules.put(JSONObject()
            .put("type", "field")
            .put("inboundTag", JSONArray().put(HEALTH_PROBE_TAG))
            .put("outboundTag", selectedExitTag))
        if (effectiveTorMode == TorConnectionMode.PROXY_TO_TOR) {
            routingRules.put(JSONObject()
                .put("type", "field")
                .put("inboundTag", JSONArray().put("dropoff-arti-underlay"))
                .put("outboundTag", effectiveChain.last()))
        }
        routingRules.put(JSONObject()
                .put("type", "field")
                .put("inboundTag", JSONArray().put(tunTag))
                .put("port", "53")
                .put("network", "udp,tcp")
                .put("outboundTag", dnsTag))
            .put(JSONObject()
                .put("type", "field")
                .put("inboundTag", JSONArray().put(dnsQueryTag))
                .put("outboundTag", selectedExitTag))
        if (blockedDomains.isNotEmpty()) {
            routingRules.put(JSONObject()
                .put("type", "field")
                .put("inboundTag", JSONArray().put(tunTag))
                .put("domain", JSONArray().apply { blockedDomains.forEach { put("domain:$it") } })
                .put("outboundTag", blockTag))
        }
        // Tor Direct / Proxy → Tor permit only Tor or block. Tor → Proxy permits
        // only nodes in the configured chain (all are dialed through Tor), Tor, or block.
        val validOutbounds = when (effectiveTorMode) {
            TorConnectionMode.TOR_DIRECT, TorConnectionMode.PROXY_TO_TOR -> setOf(torTag, blockTag)
            TorConnectionMode.TOR_TO_PROXY -> effectiveChain.toSet() + setOf(blockTag, torTag)
            TorConnectionMode.DISABLED -> nodes.map { it.tag }.toSet() + setOf(directTag, blockTag)
        }
        val advanced = AdvancedRoutingPolicy.parse(advancedRoutingText, validOutbounds)
        advanced.forEach { rule -> routingRules.put(rule.toXrayRule(tunTag)) }
        routingRules.put(JSONObject()
            .put("type", "field")
            .put("inboundTag", JSONArray().put(tunTag))
            .put("outboundTag", selectedExitTag))

        val policySystem = JSONObject()
            .put("statsInboundUplink", true)
            .put("statsInboundDownlink", true)
            .put("statsOutboundUplink", true)
            .put("statsOutboundDownlink", true)
        return JSONObject()
            .put("log", JSONObject().put("loglevel", "warning"))
            .put("dns", dns)
            .put("inbounds", inbounds)
            .put("outbounds", outbounds)
            .put("routing", JSONObject().put("domainStrategy", "AsIs").put("rules", routingRules))
            .put("stats", JSONObject())
            .put("policy", JSONObject().put("system", policySystem))
            .put("metrics", JSONObject().put("tag", METRICS_TAG))
            .put("env", JSONObject())
    }

    fun nodeProbe(node: ProxyNode, dnsSettings: DnsSettings = DnsSettings()): JSONObject {
        dnsSettings.validate()
        require(node.tag.isNotBlank()) { "Proxy node contains an empty tag" }
        val outbound = JSONObject(node.outboundJson).put("tag", node.tag)
        val directTag = uniqueInternalTag(DIRECT_TAG, mutableSetOf(node.tag))
        return JSONObject()
            .put("log", JSONObject().put("loglevel", "warning"))
            .put("dns", JSONObject()
                .put("servers", JSONArray().put(dnsSettings.dohUrl))
                .put("queryStrategy", "UseIP")
                .put("hosts", providerDnsHostMappings(dnsSettings)))
            .put("outbounds", JSONArray()
                .put(outbound)
                .put(JSONObject().put("tag", directTag).put("protocol", "freedom")))
    }

    fun validateChain(chainTags: List<String>, availableTags: Set<String>) = ProxyChainPolicy.validate(chainTags, availableTags)

    private fun AdvancedRoutingRule.toXrayRule(inboundTag: String): JSONObject {
        val rule = JSONObject().put("type", "field").put("inboundTag", JSONArray().put(inboundTag)).put("outboundTag", outboundTag)
        when (kind) {
            AdvancedRoutingRule.Kind.DOMAIN -> rule.put("domain", JSONArray().put("full:$matcher"))
            AdvancedRoutingRule.Kind.DOMAIN_SUFFIX -> rule.put("domain", JSONArray().put("domain:$matcher"))
            AdvancedRoutingRule.Kind.DOMAIN_KEYWORD -> rule.put("domain", JSONArray().put("keyword:$matcher"))
            AdvancedRoutingRule.Kind.DOMAIN_REGEX -> rule.put("domain", JSONArray().put("regexp:$matcher"))
            AdvancedRoutingRule.Kind.GEOSITE -> rule.put("domain", JSONArray().put("geosite:$matcher"))
            AdvancedRoutingRule.Kind.IP -> rule.put("ip", JSONArray().put(matcher))
            AdvancedRoutingRule.Kind.GEOIP -> rule.put("ip", JSONArray().put("geoip:$matcher"))
            AdvancedRoutingRule.Kind.SOURCE_IP -> rule.put("source", JSONArray().put(matcher))
            AdvancedRoutingRule.Kind.PORT -> { rule.put("port", matcher); rule.put("network", network) }
            AdvancedRoutingRule.Kind.SOURCE_PORT -> rule.put("sourcePort", matcher)
            AdvancedRoutingRule.Kind.NETWORK -> rule.put("network", matcher)
            AdvancedRoutingRule.Kind.PROTOCOL -> rule.put("protocol", JSONArray().put(matcher))
            AdvancedRoutingRule.Kind.USER -> rule.put("user", JSONArray().put(matcher))
        }
        return rule
    }
    private fun providerDnsHostMappings(settings: DnsSettings): JSONObject = JSONObject().apply {
        when (settings.provider) {
            digital.dropoff.mobile.privacy.DnsProvider.GOOGLE -> put("full:dns.google", "8.8.8.8")
            digital.dropoff.mobile.privacy.DnsProvider.QUAD9 -> put("full:dns.quad9.net", "9.9.9.9")
            else -> Unit
        }
    }

    private fun uniqueInternalTag(base: String, used: MutableSet<String>): String {
        var candidate = base
        var suffix = 2
        while (!used.add(candidate)) { candidate = "$base-$suffix"; suffix++ }
        return candidate
    }

    private fun applyDialerProxy(outbound: JSONObject, previousHop: String) {
        val stream = outbound.optJSONObject("streamSettings") ?: JSONObject().also { outbound.put("streamSettings", it) }
        val sockopt = stream.optJSONObject("sockopt") ?: JSONObject().also { stream.put("sockopt", it) }
        sockopt.put("dialerProxy", previousHop)
    }

    private fun clearDialerProxy(outbound: JSONObject) {
        outbound.optJSONObject("streamSettings")?.optJSONObject("sockopt")?.remove("dialerProxy")
    }
}
