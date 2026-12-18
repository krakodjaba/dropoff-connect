package digital.dropoff.mobile.data

import org.json.JSONObject

/**
 * Merge manually imported share links into one local profile without touching
 * remote subscription groups. Exact outbound duplicates are ignored; tag
 * collisions are renamed deterministically and reflected in the Xray JSON.
 */
object SubscriptionImportPolicy {
    fun mergeLocalNodes(existing: List<ProxyNode>, incoming: List<ProxyNode>): List<ProxyNode> {
        val result = existing.toMutableList()
        val identities = existing.mapTo(mutableSetOf(), ::identity)
        val tags = existing.mapTo(mutableSetOf()) { it.tag }
        incoming.forEach { node ->
            if (!identities.add(identity(node))) return@forEach
            val base = node.tag.ifBlank { "node" }.take(64)
            var tag = base
            var suffix = 2
            while (tag in tags) {
                tag = "${base.take(58)}-${suffix++}"
            }
            tags += tag
            val outbound = JSONObject(node.outboundJson).put("tag", tag).toString()
            result += node.copy(tag = tag, outboundJson = outbound)
        }
        return result
    }

    private fun identity(node: ProxyNode): String {
        val outboundWithoutTag = runCatching {
            JSONObject(node.outboundJson).apply { remove("tag") }.toString()
        }.getOrDefault(node.outboundJson)
        return "${node.protocol.lowercase()}|${node.address.lowercase()}|${node.port ?: 0}|$outboundWithoutTag"
    }
}
