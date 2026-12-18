package digital.dropoff.mobile.connection

import digital.dropoff.mobile.data.ProxyNode
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

/** Per-node Xray transport tuning. Null values inherit the imported outbound unchanged. */
data class ConnectionProfile(
    val fingerprint: String? = null,
    val fragmentEnabled: Boolean? = null,
    val fragmentPackets: String = "tlshello",
    val fragmentLengths: String = "10-20",
    val fragmentDelays: String = "5-10",
    val fragmentMaxSplit: String = "3-5",
    val muxEnabled: Boolean? = null,
    val muxConcurrency: Int = 8,
    val xudpConcurrency: Int = 16,
    val xudpProxyUdp443: String = "reject",
) {
    fun toJson(): JSONObject = JSONObject()
        .put("fingerprint", fingerprint ?: JSONObject.NULL)
        .put("fragmentEnabled", fragmentEnabled ?: JSONObject.NULL)
        .put("fragmentPackets", fragmentPackets)
        .put("fragmentLengths", fragmentLengths)
        .put("fragmentDelays", fragmentDelays)
        .put("fragmentMaxSplit", fragmentMaxSplit)
        .put("muxEnabled", muxEnabled ?: JSONObject.NULL)
        .put("muxConcurrency", muxConcurrency)
        .put("xudpConcurrency", xudpConcurrency)
        .put("xudpProxyUdp443", xudpProxyUdp443)

    companion object {
        val FINGERPRINTS = listOf("chrome", "firefox", "safari", "edge", "android", "ios", "qq", "randomized", "randomizednoalpn")

        fun fromJson(json: JSONObject): ConnectionProfile = ConnectionProfile(
            fingerprint = json.optString("fingerprint").takeUnless { it.isBlank() || it == "null" },
            fragmentEnabled = if (json.isNull("fragmentEnabled") || !json.has("fragmentEnabled")) null else json.optBoolean("fragmentEnabled"),
            fragmentPackets = json.optString("fragmentPackets", "tlshello"),
            fragmentLengths = json.optString("fragmentLengths", "10-20"),
            fragmentDelays = json.optString("fragmentDelays", "5-10"),
            fragmentMaxSplit = json.optString("fragmentMaxSplit", "3-5"),
            muxEnabled = if (json.isNull("muxEnabled") || !json.has("muxEnabled")) null else json.optBoolean("muxEnabled"),
            muxConcurrency = json.optInt("muxConcurrency", 8).coerceIn(1, 128),
            xudpConcurrency = json.optInt("xudpConcurrency", 16).coerceIn(1, 1024),
            xudpProxyUdp443 = json.optString("xudpProxyUdp443", "reject").takeIf { it in setOf("reject", "allow", "skip") } ?: "reject",
        )
    }
}

object ConnectionProfilePolicy {
    fun key(node: ProxyNode): String {
        val raw = "${node.protocol.lowercase()}|${node.address.lowercase()}|${node.port ?: 0}|${node.tag}"
        return MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.UTF_8))
            .take(16).joinToString("") { "%02x".format(it) }
    }

    fun apply(outboundJson: String, profile: ConnectionProfile): String {
        val outbound = JSONObject(outboundJson)
        val stream = outbound.optJSONObject("streamSettings")
        if (profile.fingerprint != null && stream != null) {
            require(profile.fingerprint in ConnectionProfile.FINGERPRINTS) { "Unsupported uTLS fingerprint" }
            val securitySettings = stream.optJSONObject("tlsSettings") ?: stream.optJSONObject("realitySettings")
            requireNotNull(securitySettings) { "TLS fingerprint requires a TLS or REALITY outbound" }
            securitySettings.put("fingerprint", profile.fingerprint)
        }
        if (profile.fragmentEnabled != null && stream != null) {
            require(stream.optString("network", "tcp") == "tcp") { "TCP fragmentation is only supported for TCP transports" }
            require(stream.optString("security") in setOf("tls", "reality")) { "TLS fragmentation requires TLS or REALITY security" }
            val finalmask = stream.optJSONObject("finalmask") ?: JSONObject().also { stream.put("finalmask", it) }
            val tcp = finalmask.optJSONArray("tcp") ?: JSONArray().also { finalmask.put("tcp", it) }
            val retained = JSONArray()
            for (i in 0 until tcp.length()) {
                val item = tcp.optJSONObject(i) ?: continue
                if (item.optString("type") != "fragment") retained.put(item)
            }
            if (profile.fragmentEnabled) {
                val packets = profile.fragmentPackets.trim()
                require(packets == "tlshello" || packets.matches(Regex("[1-9][0-9]?-[1-9][0-9]?"))) { "Invalid fragment packets selector" }
                val lengths = parseRangeList(profile.fragmentLengths, "fragment length", 1, 4096)
                val delays = parseRangeList(profile.fragmentDelays, "fragment delay", 0, 2000)
                val maxSplit = parseRange(profile.fragmentMaxSplit, "max split", 1, 32)
                retained.put(JSONObject()
                    .put("type", "fragment")
                    .put("settings", JSONObject()
                        .put("packets", packets)
                        .put("lengths", JSONArray().apply { lengths.forEach { put(it) } })
                        .put("delays", JSONArray().apply { delays.forEach { put(it) } })
                        .put("maxSplit", maxSplit)))
            }
            finalmask.put("tcp", retained)
            if (retained.length() == 0 && finalmask.length() == 1) stream.remove("finalmask")
        }
        if (profile.muxEnabled != null) {
            if (profile.muxEnabled) {
                require(profile.muxConcurrency in 1..128) { "Mux concurrency must be 1..128" }
                require(profile.xudpConcurrency in 1..1024) { "XUDP concurrency must be 1..1024" }
                require(profile.xudpProxyUdp443 in setOf("reject", "allow", "skip")) { "Invalid UDP/443 Mux policy" }
                outbound.put("mux", JSONObject()
                    .put("enabled", true)
                    .put("concurrency", profile.muxConcurrency)
                    .put("xudpConcurrency", profile.xudpConcurrency)
                    .put("xudpProxyUDP443", profile.xudpProxyUdp443))
            } else {
                outbound.put("mux", JSONObject().put("enabled", false))
            }
        }
        return outbound.toString()
    }

    fun supportsFingerprint(node: ProxyNode): Boolean = runCatching {
        val stream = JSONObject(node.outboundJson).optJSONObject("streamSettings") ?: return@runCatching false
        when (stream.optString("security")) {
            "tls" -> stream.optJSONObject("tlsSettings") != null
            "reality" -> stream.optJSONObject("realitySettings") != null
            else -> false
        }
    }.getOrDefault(false)
    fun supportsTlsRecovery(node: ProxyNode): Boolean {
        return runCatching {
            val stream = JSONObject(node.outboundJson).optJSONObject("streamSettings") ?: return@runCatching false
            stream.optString("security") in setOf("tls", "reality") && stream.optString("network", "tcp") == "tcp"
        }.getOrDefault(false)
    }
    /** Bounded, deterministic recovery candidates; Mux is deliberately excluded from handshake recovery. */
    fun recoveryCandidates(): List<ConnectionProfile> = listOf(
        ConnectionProfile(fingerprint = "chrome"),
        ConnectionProfile(fingerprint = "firefox"),
        ConnectionProfile(fingerprint = "safari"),
        ConnectionProfile(fingerprint = "edge"),
        ConnectionProfile(fingerprint = "randomized"),
        ConnectionProfile(fingerprint = "chrome", fragmentEnabled = true),
        ConnectionProfile(fingerprint = "firefox", fragmentEnabled = true),
    )

    private fun parseRangeList(raw: String, label: String, min: Int, max: Int): List<String> {
        val values = raw.split(',').map(String::trim).filter(String::isNotEmpty)
        require(values.isNotEmpty() && values.size <= 4) { "Provide 1..4 $label ranges" }
        values.forEach { parseRange(it, label, min, max) }
        return values
    }

    private fun parseRange(raw: String, label: String, min: Int, max: Int): String {
        val parts = raw.trim().split('-')
        require(parts.size in 1..2) { "Invalid $label range" }
        val low = parts[0].toIntOrNull() ?: error("Invalid $label range")
        val high = parts.getOrNull(1)?.toIntOrNull() ?: low
        require(low in min..max && high in low..max) { "$label must be $min..$max" }
        return if (parts.size == 1) low.toString() else "$low-$high"
    }
}
