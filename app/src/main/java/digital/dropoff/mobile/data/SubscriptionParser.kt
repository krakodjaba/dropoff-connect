package digital.dropoff.mobile.data

import digital.dropoff.mobile.core.LibXrayBridge
import org.json.JSONArray
import org.json.JSONObject

class SubscriptionParser(private val libXray: LibXrayBridge = LibXrayBridge()) {
    fun parse(text: String): List<ProxyNode> {
        require(text.isNotBlank()) { "Subscription body is empty" }
        require(text.toByteArray(Charsets.UTF_8).size <= MAX_SUBSCRIPTION_BYTES) { "Subscription is too large" }
        val converted = libXray.invoke(
            "convertShareLinksToXrayJson",
            JSONObject().put("text", text),
        )
        val outbounds = converted.optJSONArray("outbounds")
            ?: throw IllegalArgumentException("libXray parser returned no outbound list")
        val nodes = mutableListOf<ProxyNode>()
        val usedTags = mutableSetOf<String>()
        for (index in 0 until outbounds.length()) {
            val outbound = outbounds.optJSONObject(index) ?: continue
            val protocol = outbound.optString("protocol").lowercase()
            if (protocol in NON_CONNECTABLE_PROTOCOLS || protocol.isBlank()) continue
            val baseTag = outbound.optString("tag").trim().take(72).ifBlank { "node-${index + 1}" }
            var tag = baseTag
            var suffix = 2
            while (!usedTags.add(tag)) tag = "${baseTag.take(64)}-$suffix".also { suffix++ }
            outbound.put("tag", tag)
            val (address, port) = endpoint(outbound)
            nodes += ProxyNode(tag, protocol, address, port, outbound.toString())
        }
        if (nodes.isEmpty()) throw IllegalArgumentException("Subscription has no usable proxy outbounds")
        return nodes
    }

    internal fun endpoint(outbound: JSONObject): Pair<String, Int?> {
        val protocol = outbound.optString("protocol").lowercase()
        val settings = outbound.optJSONObject("settings") ?: JSONObject()
        val first = when (protocol) {
            "vmess", "vless" -> settings.optJSONArray("vnext")?.optJSONObject(0)
            "shadowsocks", "socks", "http", "trojan", "hysteria", "hysteria2" -> settings.optJSONArray("servers")?.optJSONObject(0)
            "wireguard" -> settings.optJSONArray("peers")?.optJSONObject(0)
            else -> null
        }
        val address = first?.optString("address")?.takeIf { !it.isNullOrBlank() }
            ?: first?.optString("server")?.takeIf { !it.isNullOrBlank() }
            ?: first?.optString("endpoint")?.takeIf { !it.isNullOrBlank() }
            ?: settings.optString("address").takeIf { it.isNotBlank() && it != "null" }
            ?: settings.optString("server").takeIf { it.isNotBlank() && it != "null" }
            ?: ""
        val port = (first?.optInt("port")?.takeIf { it in 1..65535 }
            ?: settings.optInt("port").takeIf { it in 1..65535 })
        return address to port
    }

    private companion object {
        const val MAX_SUBSCRIPTION_BYTES = 16 * 1024 * 1024
        val NON_CONNECTABLE_PROTOCOLS = setOf("freedom", "blackhole", "dns", "loopback", "tun")
    }
}
