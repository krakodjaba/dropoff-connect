package digital.dropoff.mobile.data

import org.junit.Assert.assertEquals
import org.junit.Test

class SubscriptionGroupTest {
    @Test fun groupRoundTripsMetadataAndNodes() {
        val node = ProxyNode("edge-a", "vless", "203.0.113.10", 443, "{\"protocol\":\"vless\"}")
        val metadata = SubscriptionMetadata(title = "Primary", uploadBytes = 10, downloadBytes = 20, totalBytes = 100, expiresAtEpochSeconds = 1_900_000_000)
        val original = SubscriptionGroup("id-1", "Home", "https://example.invalid/sub", metadata, listOf(node), 123456L, setOf("node-removed"))
        val restored = SubscriptionGroup.fromJson(original.toJson())
        assertEquals(original, restored)
    }
}
