package digital.dropoff.mobile.routing

import org.junit.Assert.*
import org.junit.Test

class AdvancedRoutingPolicyTest {
    private val tags = setOf("node-a", "dropoff-direct", "dropoff-block", "dropoff-tor")

    @Test fun parsesDomainIpPortAndNetworkRules() {
        val rules = AdvancedRoutingPolicy.parse("""
            DOMAIN|example.com|node-a
            IP|203.0.113.0/24|dropoff-direct
            PORT|443-8443|tcp|dropoff-tor
            NETWORK|udp|dropoff-block
        """.trimIndent(), tags)
        assertEquals(4, rules.size)
        assertEquals(AdvancedRoutingRule.Kind.DOMAIN, rules[0].kind)
        assertEquals("203.0.113.0/24", rules[1].matcher)
        assertEquals("443-8443", rules[2].matcher)
        assertEquals("udp", rules[3].matcher)
    }

    @Test fun rejectsUnknownOutboundAndMalformedRule() {
        assertThrows(IllegalArgumentException::class.java) {
            AdvancedRoutingPolicy.parse("DOMAIN|example.com|missing", tags)
        }
        assertThrows(IllegalArgumentException::class.java) {
            AdvancedRoutingPolicy.parse("PORT|70000|tcp|node-a", tags)
        }
    }

    @Test fun rejectsHostnamesInIpRules() {
        assertThrows(IllegalArgumentException::class.java) {
            AdvancedRoutingPolicy.parse("IP|internal.example/24|node-a", tags)
        }
    }

    @Test fun rejectsAmbiguousIPv4AndOversizedInput() {
        assertThrows(IllegalArgumentException::class.java) {
            AdvancedRoutingPolicy.parse("IP|010.0.0.1/32|node-a", tags)
        }
        assertThrows(IllegalArgumentException::class.java) {
            AdvancedRoutingPolicy.parse("#".repeat(AdvancedRoutingPolicy.MAX_INPUT_CHARS + 1), tags)
        }
    }
    @Test fun parsesExtendedXrayMatchers() {
        val rules = AdvancedRoutingPolicy.parse("""
            DOMAIN_SUFFIX|example.com|node-a
            DOMAIN_KEYWORD|tracker|dropoff-block
            DOMAIN_REGEX|.*\\\\.example\\\\.org|node-a
            GEOSITE|category-ads-all|dropoff-block
            GEOIP|private|dropoff-direct
            SOURCE_IP|192.0.2.0/24|node-a
            SOURCE_PORT|1000-2000|node-a
            PROTOCOL|bittorrent|dropoff-block
            USER|user@example.com|node-a
        """.trimIndent(), tags)
        assertEquals(9, rules.size)
        assertEquals(AdvancedRoutingRule.Kind.GEOSITE, rules[3].kind)
        assertEquals(AdvancedRoutingRule.Kind.SOURCE_PORT, rules[6].kind)
    }

    @Test fun rejectsMalformedGeoAndProtocolMatchers() {
        assertThrows(IllegalArgumentException::class.java) { AdvancedRoutingPolicy.parse("GEOIP|bad tag|node-a", tags) }
        assertThrows(IllegalArgumentException::class.java) { AdvancedRoutingPolicy.parse("PROTOCOL|ssh|node-a", tags) }
    }
}
