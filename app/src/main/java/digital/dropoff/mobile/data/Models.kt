package digital.dropoff.mobile.data

import org.json.JSONArray
import org.json.JSONObject

enum class SubscriptionProvider {
    AUTO, REMNAWAVE, THREE_X_UI
}

data class SubscriptionMetadata(
    val title: String? = null,
    val uploadBytes: Long? = null,
    val downloadBytes: Long? = null,
    val totalBytes: Long? = null,
    val expiresAtEpochSeconds: Long? = null,
    val updateIntervalHours: Int? = null,
    val supportUrl: String? = null,
    val webPageUrl: String? = null,
    val refillAtEpochSeconds: Long? = null,
    val announce: String? = null,
    val hwidActive: Boolean = false,
    val hwidLimit: Boolean = false,
    val hwidNotSupported: Boolean = false,
    val hwidLimitReached: Boolean = false,
) {
    val usedBytes: Long get() {
        val upload = (uploadBytes ?: 0L).coerceAtLeast(0L)
        val download = (downloadBytes ?: 0L).coerceAtLeast(0L)
        return if (Long.MAX_VALUE - upload < download) Long.MAX_VALUE else upload + download
    }

    fun toJson(): JSONObject = JSONObject()
        .putNullable("title", title)
        .putNullable("uploadBytes", uploadBytes)
        .putNullable("downloadBytes", downloadBytes)
        .putNullable("totalBytes", totalBytes)
        .putNullable("expiresAtEpochSeconds", expiresAtEpochSeconds)
        .putNullable("updateIntervalHours", updateIntervalHours)
        .putNullable("supportUrl", supportUrl)
        .putNullable("webPageUrl", webPageUrl)
        .putNullable("refillAtEpochSeconds", refillAtEpochSeconds)
        .putNullable("announce", announce)
        .put("hwidActive", hwidActive)
        .put("hwidLimit", hwidLimit)
        .put("hwidNotSupported", hwidNotSupported)
        .put("hwidLimitReached", hwidLimitReached)

    companion object {
        fun fromJson(json: JSONObject?): SubscriptionMetadata? {
            if (json == null) return null
            return SubscriptionMetadata(
                title = json.optString("title").takeUnless { it.isBlank() || it == "null" },
                uploadBytes = json.optLongOrNull("uploadBytes"),
                downloadBytes = json.optLongOrNull("downloadBytes"),
                totalBytes = json.optLongOrNull("totalBytes"),
                expiresAtEpochSeconds = json.optLongOrNull("expiresAtEpochSeconds"),
                updateIntervalHours = json.optIntOrNull("updateIntervalHours"),
                supportUrl = json.optString("supportUrl").takeUnless { it.isBlank() || it == "null" },
                webPageUrl = json.optString("webPageUrl").takeUnless { it.isBlank() || it == "null" },
                refillAtEpochSeconds = json.optLongOrNull("refillAtEpochSeconds"),
                announce = json.optString("announce").takeUnless { it.isBlank() || it == "null" },
                hwidActive = json.optBoolean("hwidActive"),
                hwidLimit = json.optBoolean("hwidLimit"),
                hwidNotSupported = json.optBoolean("hwidNotSupported"),
                hwidLimitReached = json.optBoolean("hwidLimitReached"),
            )
        }
    }
}

data class ProxyNode(
    val tag: String,
    val protocol: String,
    val address: String,
    val port: Int?,
    val outboundJson: String,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("tag", tag)
        .put("protocol", protocol)
        .put("address", address)
        .put("port", port ?: JSONObject.NULL)
        .put("outbound", JSONObject(outboundJson))

    companion object {
        fun fromJson(json: JSONObject): ProxyNode {
            val outbound = json.optJSONObject("outbound") ?: JSONObject()
            val protocol = json.optString("protocol", outbound.optString("protocol", "unknown"))
            return ProxyNode(
                tag = json.optString("tag", outbound.optString("tag", "node")),
                protocol = protocol,
                address = json.optString("address"),
                port = if (json.isNull("port")) null else json.optInt("port").takeIf { it > 0 },
                outboundJson = outbound.toString(),
            )
        }
    }
}


data class SubscriptionGroup(
    val id: String,
    val name: String,
    val url: String,
    val metadata: SubscriptionMetadata,
    val nodes: List<ProxyNode>,
    val updatedAt: Long,
    val excludedNodeTags: Set<String> = emptySet(),
) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id).put("name", name).put("url", url)
        .put("metadata", metadata.toJson()).put("nodes", nodes.toJsonArray())
        .put("updatedAt", updatedAt)
        .put("excludedNodeTags", JSONArray().apply { excludedNodeTags.forEach { put(it) } })

    companion object {
        fun fromJson(json: JSONObject): SubscriptionGroup {
            val nodeArray = json.optJSONArray("nodes") ?: JSONArray()
            val nodes = (0 until nodeArray.length()).mapNotNull { nodeArray.optJSONObject(it)?.let(ProxyNode::fromJson) }
            val excluded = json.optJSONArray("excludedNodeTags")?.let { array -> (0 until array.length()).mapNotNull { array.optString(it).takeIf(String::isNotBlank) }.toSet() }.orEmpty()
            return SubscriptionGroup(
                id = json.optString("id"), name = json.optString("name", "Subscription"),
                url = json.optString("url"),
                metadata = SubscriptionMetadata.fromJson(json.optJSONObject("metadata")) ?: SubscriptionMetadata(),
                nodes = nodes, updatedAt = json.optLong("updatedAt", 0L), excludedNodeTags = excluded,
            )
        }
    }
}

data class SubscriptionResponse(
    val body: String,
    val contentType: String?,
    val metadata: SubscriptionMetadata,
    val finalUrlHost: String,
)

data class VpnState(
    val status: Status = Status.DISCONNECTED,
    val detail: String? = null,
    val connectivityStatus: ConnectivityStatus = ConnectivityStatus.UNKNOWN,
    val probeLatencyMs: Long? = null,
) {
    enum class Status { DISCONNECTED, STARTING, CONNECTED, STOPPING, ERROR }
    enum class ConnectivityStatus { UNKNOWN, HEALTHY, INTERNET_UNAVAILABLE, PROXY_UNREACHABLE }
    val isConnected: Boolean get() = status == Status.CONNECTED
}

fun List<ProxyNode>.toJsonArray(): JSONArray = JSONArray().also { array ->
    forEach { array.put(it.toJson()) }
}

fun JSONObject.putNullable(name: String, value: Any?): JSONObject =
    put(name, value ?: JSONObject.NULL)

private fun JSONObject.optLongOrNull(name: String): Long? =
    if (isNull(name) || !has(name)) null else optLong(name).takeIf { it >= 0L }

private fun JSONObject.optIntOrNull(name: String): Int? =
    if (isNull(name) || !has(name)) null else optInt(name).takeIf { it > 0 }
