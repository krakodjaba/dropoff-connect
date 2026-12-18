package digital.dropoff.mobile.core

import digital.dropoff.mobile.data.ProxyNode
import org.junit.Assert.*
import org.junit.Test
import digital.dropoff.mobile.tor.TorConnectionMode
import digital.dropoff.mobile.tor.TorSettings
import digital.dropoff.mobile.security.LocalProxyCredentials

class TorRoutingFailClosedTest {
    private val node = ProxyNode(
        tag = "node-a",
        protocol = "vless",
        address = "192.0.2.10",
        port = 443,
        outboundJson = """{"protocol":"vless","settings":{"vnext":[]}}""",
    )

    @Test fun torModeRejectsDirectAndNonTorOutboundsInAdvancedRules() {
        assertThrows(IllegalArgumentException::class.java) {
            XrayConfigFactory.create(
                nodes = listOf(node),
                selectedTag = node.tag,
                torEnabled = true,
                advancedRoutingText = "NETWORK|udp|dropoff-direct",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            XrayConfigFactory.create(
                nodes = listOf(node),
                selectedTag = node.tag,
                torEnabled = true,
                advancedRoutingText = "DOMAIN|example.com|node-a",
            )
        }
    }

    @Test fun torModeAcceptsOnlyTorOrBlackholeTargets() {
        XrayConfigFactory.create(
            nodes = listOf(node),
            selectedTag = node.tag,
            torEnabled = true,
            advancedRoutingText = "DOMAIN|example.com|dropoff-tor\nDOMAIN|tracker.example|dropoff-block",
        )
    }
    @Test fun proxyUnderlayUsesDedicatedPortAwayFromCommon10808() {
        assertEquals(18080, TorSettings.DEFAULT_UNDERLAY_SOCKS_PORT)
        assertNotEquals(TorSettings.LEGACY_UNDERLAY_SOCKS_PORT, TorSettings.DEFAULT_UNDERLAY_SOCKS_PORT)
    }

    @Test fun proxyUnderlayAddsDedicatedLocalSocksInboundAndRoute() {
        val config = XrayConfigFactory.create(
            nodes = listOf(node), selectedTag = node.tag, chainTags = listOf(node.tag),
            torEnabled = true, torMode = TorConnectionMode.PROXY_TO_TOR,
            torUnderlayPort = 18080,
            torUnderlayCredentials = testCredentials(),
        )
        val inbounds = config.getJSONArray("inbounds")
        val underlay = (0 until inbounds.length()).map { inbounds.getJSONObject(it) }
            .first { it.optString("tag") == "dropoff-arti-underlay" }
        assertEquals("127.0.0.1", underlay.getString("listen"))
        assertEquals(18080, underlay.getInt("port"))
        val settings = underlay.getJSONObject("settings")
        assertEquals("password", settings.getString("auth"))
        assertEquals("test-user-token-123456", settings.getJSONArray("users").getJSONObject(0).getString("user"))
        assertEquals("test-password-token-123456789", settings.getJSONArray("users").getJSONObject(0).getString("pass"))
        assertFalse(settings.has("accounts"))
        val rules = config.getJSONObject("routing").getJSONArray("rules")
        assertTrue((0 until rules.length()).map { rules.getJSONObject(it) }.any {
            it.optString("outboundTag") == node.tag && it.optJSONArray("inboundTag")?.optString(0) == "dropoff-arti-underlay"
        })
    }


    @Test fun healthProbeInboundIsEphemeralAuthenticatedLoopbackAndUsesSelectedExit() {
        val credentials = LocalProxyCredentials(
            port = 43128,
            username = "health-user-token-123456",
            password = "health-password-token-123456789",
        )
        val config = XrayConfigFactory.create(
            nodes = listOf(node), selectedTag = node.tag, metricsPort = 43127, healthProbeCredentials = credentials,
        )
        val inbounds = config.getJSONArray("inbounds")
        val health = (0 until inbounds.length()).map { inbounds.getJSONObject(it) }
            .first { it.optString("tag") == XrayConfigFactory.HEALTH_PROBE_TAG }
        assertEquals("127.0.0.1", health.getString("listen"))
        assertEquals(credentials.port, health.getInt("port"))
        assertEquals("password", health.getJSONObject("settings").getString("auth"))
        assertEquals(credentials.username, health.getJSONObject("settings").getJSONArray("users").getJSONObject(0).getString("user"))
        val rules = config.getJSONObject("routing").getJSONArray("rules")
        assertTrue((0 until rules.length()).map { rules.getJSONObject(it) }.any {
            it.optString("outboundTag") == node.tag && it.optJSONArray("inboundTag")?.optString(0) == XrayConfigFactory.HEALTH_PROBE_TAG
        })
    }

    @Test fun healthProbePortCannotCollideWithMetricsOrTorPorts() {
        val credentials = LocalProxyCredentials(
            port = 9150,
            username = "health-user-token-123456",
            password = "health-password-token-123456789",
        )
        assertThrows(IllegalArgumentException::class.java) {
            XrayConfigFactory.create(nodes = listOf(node), selectedTag = node.tag, healthProbeCredentials = credentials)
        }
    }

    @Test fun importedNodeTagsCannotCollideWithInternalMetricsTags() {
        for (reservedTag in setOf(XrayConfigFactory.METRICS_TAG, XrayConfigFactory.METRICS_PROBE_TAG)) {
            assertThrows(IllegalArgumentException::class.java) {
                XrayConfigFactory.create(
                    nodes = listOf(node.copy(tag = reservedTag)),
                    selectedTag = reservedTag,
                )
            }
        }
    }

    @Test fun metricsUseAuthenticatedLoopbackSocksAndInternalMetricsOutbound() {
        val metricsPort = 43127
        val credentials = LocalProxyCredentials(
            port = metricsPort,
            username = "metrics-user-token-123456",
            password = "metrics-password-token-123456789",
        )
        val config = XrayConfigFactory.create(
            nodes = listOf(node), selectedTag = node.tag,
            metricsPort = metricsPort, metricsCredentials = credentials,
        )
        val metrics = config.getJSONObject("metrics")
        assertEquals(XrayConfigFactory.METRICS_TAG, metrics.getString("tag"))
        assertFalse("No direct, unauthenticated HTTP listener may be created", metrics.has("listen"))

        val inbounds = config.getJSONArray("inbounds")
        val inbound = (0 until inbounds.length()).map { inbounds.getJSONObject(it) }
            .first { it.optString("tag") == XrayConfigFactory.METRICS_PROBE_TAG }
        assertEquals("127.0.0.1", inbound.getString("listen"))
        assertEquals(metricsPort, inbound.getInt("port"))
        val settings = inbound.getJSONObject("settings")
        assertEquals("password", settings.getString("auth"))
        assertEquals(credentials.username, settings.getJSONArray("users").getJSONObject(0).getString("user"))
        assertEquals(credentials.password, settings.getJSONArray("users").getJSONObject(0).getString("pass"))

        val rules = config.getJSONObject("routing").getJSONArray("rules")
        assertTrue((0 until rules.length()).map { rules.getJSONObject(it) }.any {
            it.optString("outboundTag") == XrayConfigFactory.METRICS_TAG &&
                it.optJSONArray("inboundTag")?.optString(0) == XrayConfigFactory.METRICS_PROBE_TAG &&
                it.optString("port") == "80"
        })
    }

    @Test fun defaultMetricsPortIsEphemeralAndAvoidsTorEndpoints() {
        val config = XrayConfigFactory.create(nodes = listOf(node), selectedTag = node.tag)
        val inbounds = config.getJSONArray("inbounds")
        val metricsPort = (0 until inbounds.length()).map { inbounds.getJSONObject(it) }
            .first { it.optString("tag") == XrayConfigFactory.METRICS_PROBE_TAG }.getInt("port")
        assertTrue(metricsPort in 1024..65535)
        assertNotEquals(9150, metricsPort)
        assertNotEquals(18080, metricsPort)
    }

    @Test fun metricsPortMustNotCollideWithTorOrUnderlay() {
        assertThrows(IllegalArgumentException::class.java) {
            XrayConfigFactory.create(nodes = listOf(node), selectedTag = node.tag, metricsPort = 9150)
        }
        assertThrows(IllegalArgumentException::class.java) {
            XrayConfigFactory.create(nodes = listOf(node), selectedTag = node.tag, metricsPort = 18080)
        }
    }

    @Test fun proxyToTorLocalInboundIsNotCreatedWithoutTor() {
        val config = XrayConfigFactory.create(
            nodes = listOf(node), selectedTag = node.tag, torEnabled = false,
        )
        val inbounds = config.getJSONArray("inbounds")
        assertTrue((0 until inbounds.length()).map { inbounds.getJSONObject(it) }
            .none { it.optString("tag") == "dropoff-arti-underlay" })
    }

    @Test fun torCanBeFirstHopBeforeProxyChain() {
        val config = XrayConfigFactory.create(
            nodes = listOf(node), selectedTag = node.tag, chainTags = listOf(node.tag),
            torEnabled = true, torMode = TorConnectionMode.TOR_TO_PROXY,
        )
        val outbounds = config.getJSONArray("outbounds")
        val nodeOutbound = (0 until outbounds.length()).map { outbounds.getJSONObject(it) }.first { it.optString("tag") == node.tag }
        assertEquals("dropoff-tor", nodeOutbound.getJSONObject("streamSettings").getJSONObject("sockopt").getString("dialerProxy"))
    }

    @Test fun torToProxyRejectsDirectAndNodesOutsideTheConfiguredChain() {
        val unused = node.copy(tag = "node-unused")
        assertThrows(IllegalArgumentException::class.java) {
            XrayConfigFactory.create(
                nodes = listOf(node, unused), selectedTag = node.tag, chainTags = listOf(node.tag),
                torEnabled = true, torMode = TorConnectionMode.TOR_TO_PROXY,
                advancedRoutingText = "NETWORK|udp|dropoff-direct",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            XrayConfigFactory.create(
                nodes = listOf(node, unused), selectedTag = node.tag, chainTags = listOf(node.tag),
                torEnabled = true, torMode = TorConnectionMode.TOR_TO_PROXY,
                advancedRoutingText = "DOMAIN|example.com|node-unused",
            )
        }
    }

    @Test fun proxyUnderlayUsesSelectedMultiHopChain() {
        val entry = node
        val exit = node.copy(tag = "node-b", address = "192.0.2.11")
        val config = XrayConfigFactory.create(
            nodes = listOf(entry, exit), selectedTag = exit.tag, chainTags = listOf(entry.tag, exit.tag),
            torEnabled = true, torMode = TorConnectionMode.PROXY_TO_TOR,
            torUnderlayPort = 18080,
            torUnderlayCredentials = testCredentials(),
        )
        val outbounds = config.getJSONArray("outbounds")
        val entryOutbound = (0 until outbounds.length()).map { outbounds.getJSONObject(it) }.first { it.optString("tag") == entry.tag }
        val exitOutbound = (0 until outbounds.length()).map { outbounds.getJSONObject(it) }.first { it.optString("tag") == exit.tag }
        assertEquals(null, entryOutbound.optJSONObject("streamSettings")?.optJSONObject("sockopt")?.optString("dialerProxy"))
        assertEquals(entry.tag, exitOutbound.getJSONObject("streamSettings").getJSONObject("sockopt").getString("dialerProxy"))
    }

    @Test fun torToProxyMultiHopStartsTheEntryNodeThroughTor() {
        val entry = node
        val exit = node.copy(tag = "node-b", address = "192.0.2.11")
        val config = XrayConfigFactory.create(
            nodes = listOf(entry, exit), selectedTag = exit.tag, chainTags = listOf(entry.tag, exit.tag),
            torEnabled = true, torMode = TorConnectionMode.TOR_TO_PROXY,
        )
        val outbounds = config.getJSONArray("outbounds")
        val entryOutbound = (0 until outbounds.length()).map { outbounds.getJSONObject(it) }.first { it.optString("tag") == entry.tag }
        val exitOutbound = (0 until outbounds.length()).map { outbounds.getJSONObject(it) }.first { it.optString("tag") == exit.tag }
        assertEquals("dropoff-tor", entryOutbound.getJSONObject("streamSettings").getJSONObject("sockopt").getString("dialerProxy"))
        assertEquals(entry.tag, exitOutbound.getJSONObject("streamSettings").getJSONObject("sockopt").getString("dialerProxy"))
    }

    @Test fun proxyToTorRejectsMissingLocalSocksCredentials() {
        assertThrows(IllegalArgumentException::class.java) {
            XrayConfigFactory.create(
                nodes = listOf(node), selectedTag = node.tag, chainTags = listOf(node.tag),
                torEnabled = true, torMode = TorConnectionMode.PROXY_TO_TOR,
                torUnderlayPort = 18080,
            )
        }
    }

    private fun testCredentials() = LocalProxyCredentials(
        port = 18080,
        username = "test-user-token-123456",
        password = "test-password-token-123456789",
    )

}
