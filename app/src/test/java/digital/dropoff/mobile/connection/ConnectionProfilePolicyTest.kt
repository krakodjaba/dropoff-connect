package digital.dropoff.mobile.connection

import digital.dropoff.mobile.data.ProxyNode
import org.junit.Assert.*
import org.junit.Test
import org.json.JSONObject

class ConnectionProfilePolicyTest {
    private val vless = """{"protocol":"vless","settings":{},"streamSettings":{"network":"tcp","security":"tls","tlsSettings":{"serverName":"example.com"}}}"""

    @Test fun appliesFingerprintToTlsAndFragmentToFinalmask() {
        val result = JSONObject(ConnectionProfilePolicy.apply(vless, ConnectionProfile(
            fingerprint = "firefox", fragmentEnabled = true,
        )))
        val stream = result.getJSONObject("streamSettings")
        assertEquals("firefox", stream.getJSONObject("tlsSettings").getString("fingerprint"))
        val fragment = stream.getJSONObject("finalmask").getJSONArray("tcp").getJSONObject(0)
        assertEquals("fragment", fragment.getString("type"))
        assertEquals("tlshello", fragment.getJSONObject("settings").getString("packets"))
    }

    @Test fun preservesUnrelatedFinalmaskEntries() {
        val source = JSONObject(vless).put("streamSettings",
            JSONObject(vless).getJSONObject("streamSettings").put("finalmask",
                JSONObject().put("tcp", org.json.JSONArray().put(JSONObject().put("type","proxyprotocol").put("settings",JSONObject())))))
        val result = JSONObject(ConnectionProfilePolicy.apply(source.toString(), ConnectionProfile(fragmentEnabled = true)))
        assertEquals("proxyprotocol", result.getJSONObject("streamSettings").getJSONObject("finalmask").getJSONArray("tcp").getJSONObject(0).getString("type"))
    }

    @Test fun appliesMuxAndRejectsInvalidRanges() {
        val result = JSONObject(ConnectionProfilePolicy.apply(vless, ConnectionProfile(muxEnabled = true)))
        assertEquals(8, result.getJSONObject("mux").getInt("concurrency"))
        assertThrows(IllegalArgumentException::class.java) {
            ConnectionProfilePolicy.apply(vless, ConnectionProfile(fragmentEnabled = true, fragmentLengths = "0-20"))
        }
    }

    @Test fun keyIsStableAndEndpointScoped() {
        val a = ProxyNode("a","vless","example.com",443,vless)
        val b = a.copy(address = "other.example")
        assertEquals(ConnectionProfilePolicy.key(a), ConnectionProfilePolicy.key(a))
        assertNotEquals(ConnectionProfilePolicy.key(a), ConnectionProfilePolicy.key(b))
    }
}
