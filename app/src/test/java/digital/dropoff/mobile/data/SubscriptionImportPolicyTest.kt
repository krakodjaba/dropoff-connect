package digital.dropoff.mobile.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class SubscriptionImportPolicyTest {
    private fun node(tag: String, host: String, outboundTag: String = tag) = ProxyNode(
        tag = tag,
        protocol = "vless",
        address = host,
        port = 443,
        outboundJson = JSONObject()
            .put("protocol", "vless")
            .put("tag", outboundTag)
            .put("settings", JSONObject().put("vnext", org.json.JSONArray().put(JSONObject().put("address", host).put("port", 443))))
            .toString(),
    )

    @Test fun preservesExistingNodesAndAppendsNewOnes() {
        val old = node("old", "old.example")
        val added = node("new", "new.example")
        val merged = SubscriptionImportPolicy.mergeLocalNodes(listOf(old), listOf(added))
        assertEquals(2, merged.size)
        assertEquals(old, merged[0])
        assertEquals("new", merged[1].tag)
        assertEquals("new", JSONObject(merged[1].outboundJson).getString("tag"))
    }

    @Test fun exactDuplicateIsNotAddedTwice() {
        val old = node("same", "same.example")
        assertEquals(listOf(old), SubscriptionImportPolicy.mergeLocalNodes(listOf(old), listOf(old)))
    }

    @Test fun conflictingTagsAreRenamedInsideOutboundJson() {
        val old = node("edge", "one.example")
        val added = node("edge", "two.example")
        val merged = SubscriptionImportPolicy.mergeLocalNodes(listOf(old), listOf(added))
        assertEquals(2, merged.size)
        assertEquals("edge-2", merged[1].tag)
        assertEquals("edge-2", JSONObject(merged[1].outboundJson).getString("tag"))
        assertNotEquals(merged[0].tag, merged[1].tag)
        val repeatedImport = SubscriptionImportPolicy.mergeLocalNodes(merged, listOf(added))
        assertEquals("Repeated imports must not create edge-3", 2, repeatedImport.size)
    }
}
