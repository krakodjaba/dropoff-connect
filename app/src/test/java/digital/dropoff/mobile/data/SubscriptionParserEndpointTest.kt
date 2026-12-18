package digital.dropoff.mobile.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class SubscriptionParserEndpointTest {
    @Test fun extractsHysteria2ServerEndpoint() {
        val outbound = JSONObject()
            .put("protocol", "hysteria2")
            .put("settings", JSONObject().put("servers",
                org.json.JSONArray().put(JSONObject().put("address", "h2.example.net").put("port", 443))))
        val endpoint = SubscriptionParser().endpoint(outbound)
        assertEquals("h2.example.net", endpoint.first)
        assertEquals(443, endpoint.second)
    }

    @Test fun extractsLegacyHysteriaServerEndpoint() {
        val outbound = JSONObject()
            .put("protocol", "hysteria")
            .put("settings", JSONObject().put("servers",
                org.json.JSONArray().put(JSONObject().put("server", "legacy-h2.example.net").put("port", 8443))))
        val endpoint = SubscriptionParser().endpoint(outbound)
        assertEquals("legacy-h2.example.net", endpoint.first)
        assertEquals(8443, endpoint.second)
    }
}
