package digital.dropoff.mobile.diagnostics

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class XrayMetricsParserTest {
    @Test fun metricsClientCanBeDisabledByClearingSessionCredentials() {
        val client = XrayMetricsClient(
            digital.dropoff.mobile.security.LocalProxyCredentials(
                port = 43127,
                username = "metrics-user-token-123456",
                password = "metrics-password-token-123456789",
            ),
        )
        client.setCredentials(null)
        assertNull(client.read())
    }

    @Test fun countsTunInboundOnlyAndDoesNotDoubleCountProxyHops() {
        val body = """{
          "stats": {
            "inbound": { "dropoff-tun": { "traffic": { "uplink": 100, "downlink": 200 } } },
            "outbound": {
              "entry": { "traffic": { "uplink": 100, "downlink": 200 } },
              "exit": { "traffic": { "uplink": 100, "downlink": 200 } }
            }
          }
        }"""
        val snapshot = XrayMetricsParser.parse(body)
        assertEquals(100L, snapshot.uploadBytes)
        assertEquals(200L, snapshot.downloadBytes)
    }


    @Test fun parsesActualXrayExpvarShapeWithoutTrafficSegment() {
        val body = """{
          "stats": {
            "inbound": { "dropoff-tun": { "uplink": 1234, "downlink": 5678 } },
            "outbound": {
              "entry": { "uplink": 1234, "downlink": 5678 },
              "exit": { "uplink": 1234, "downlink": 5678 }
            }
          }
        }"""
        val snapshot = XrayMetricsParser.parse(body)
        assertEquals(1234L, snapshot.uploadBytes)
        assertEquals(5678L, snapshot.downloadBytes)
    }

    @Test fun saturatesAtLongMaxWhenCountersOverflow() {
        val body = """{"inbound":{"dropoff-tun":{"traffic":{"uplink":9223372036854775807,"downlink":5}},"dropoff-arti-underlay":{"traffic":{"uplink":7,"downlink":9}}}}"""
        val snapshot = XrayMetricsParser.parse(body)
        assertEquals(Long.MAX_VALUE, snapshot.uploadBytes)
        assertEquals(5L, snapshot.downloadBytes)
    }
}
