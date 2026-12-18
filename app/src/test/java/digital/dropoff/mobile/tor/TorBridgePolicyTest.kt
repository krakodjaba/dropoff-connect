package digital.dropoff.mobile.tor

import org.junit.Assert.*
import org.junit.Test

class TorBridgePolicyTest {
    private val fp = "0123456789ABCDEF0123456789ABCDEF01234567"
    private val obfsCert = "abcdefghijklmnopqrstuvwx0123456789+/=="

    @Test fun acceptsVanillaBridgeAndOptionalKeyword() {
        assertEquals(listOf("Bridge 192.0.2.10:443 \$${fp}"), TorBridgePolicy.normalize("Bridge 192.0.2.10:443 $fp"))
    }

    @Test fun rejectsBridgeHostnameAndObfsTransportInVanillaMode() {
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("bridge.example.com:443 $fp")
        }
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("obfs4 192.0.2.10:443 $fp cert=$obfsCert iat-mode=0")
        }
    }

    @Test fun acceptsObfs4BridgeWithRequiredParameters() {
        val normalized = TorBridgePolicy.normalize(
            "obfs4 192.0.2.10:443 $fp cert=$obfsCert iat-mode=0",
            TorTransportMode.OBFS4,
        )
        assertTrue(normalized.single().startsWith("Bridge obfs4 192.0.2.10:443 \$$fp"))
        assertTrue(normalized.single().contains("cert=$obfsCert iat-mode=0"))
    }

    @Test fun acceptsWebTunnelBridgeHostnameAndHttpsEndpoint() {
        val normalized = TorBridgePolicy.normalize(
            "webtunnel bridge.example.net:443 $fp url=https://bridge.example.net/ ver=0.0.1",
            TorTransportMode.WEBTUNNEL,
        )
        assertEquals("Bridge webtunnel bridge.example.net:443 \$$fp url=https://bridge.example.net/ ver=0.0.1", normalized.single())
    }

    @Test fun acceptsSnowflakeParametersAndRejectsMismatchedFingerprint() {
        val line = "snowflake 192.0.2.3:80 $fp fingerprint=$fp url=https://cdn.example.net/ fronts=cdn.example.net ice=stun:stun.example.net:3478 utls-imitate=hellorandomizedalpn"
        assertTrue(TorBridgePolicy.normalize(line, TorTransportMode.SNOWFLAKE).single().contains("utls-imitate=hellorandomizedalpn"))
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize(line.replace("fingerprint=$fp", "fingerprint=${"F".repeat(40)}"), TorTransportMode.SNOWFLAKE)
        }
    }


    @Test fun acceptsSnowflakeLegacyFrontAndModernFrontsParameters() {
        val legacy = "snowflake 192.0.2.3:80 $fp fingerprint=$fp url=https://cdn.example.net/ front=cdn.example.net ice=stun:stun.example.net:3478"
        val modern = "snowflake 192.0.2.3:80 $fp fingerprint=$fp url=https://cdn.example.net/ fronts=cdn.example.net,www.example.net ice=stun:stun.example.net:3478"
        assertTrue(TorBridgePolicy.normalize(legacy, TorTransportMode.SNOWFLAKE).single().contains("front=cdn.example.net"))
        assertTrue(TorBridgePolicy.normalize(modern, TorTransportMode.SNOWFLAKE).single().contains("fronts=cdn.example.net,www.example.net"))
    }

    @Test fun rejectsInvalidSnowflakeFrontAndStunParameters() {
        val invalidFront = "snowflake 192.0.2.3:80 $fp fingerprint=$fp url=https://cdn.example.net/ fronts=not a domain ice=stun:stun.example.net:3478"
        val invalidIce = "snowflake 192.0.2.3:80 $fp fingerprint=$fp url=https://cdn.example.net/ front=cdn.example.net ice=https://stun.example.net"
        assertThrows(IllegalArgumentException::class.java) { TorBridgePolicy.normalize(invalidFront, TorTransportMode.SNOWFLAKE) }
        assertThrows(IllegalArgumentException::class.java) { TorBridgePolicy.normalize(invalidIce, TorTransportMode.SNOWFLAKE) }
    }

    @Test fun rejectsTransportMismatchAndInvalidParameters() {
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("webtunnel bridge.example.net:443 $fp url=https://bridge.example.net/ ver=0.0.1", TorTransportMode.OBFS4)
        }
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("obfs4 192.0.2.10:443 $fp cert=short iat-mode=2", TorTransportMode.OBFS4)
        }
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("webtunnel bridge.example.net:443 $fp url=http://bridge.example.net/ ver=0.0.1", TorTransportMode.WEBTUNNEL)
        }
    }

    @Test fun rejectsAmbiguousIPv4AndInvalidFingerprint() {
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("192.000.2.10:443 $fp")
        }
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("192.0.2.10:443 DEAD")
        }
    }

    @Test fun rejectsOversizedBridgeInput() {
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("#".repeat(TorBridgePolicy.MAX_INPUT_CHARS + 1))
        }
    }

    @Test fun rejectsLeadingZeroIPv4AndScopedIPv6() {
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("192.0.2.10:443 $fp\n192.00.2.11:443 $fp")
        }
        assertThrows(IllegalArgumentException::class.java) {
            TorBridgePolicy.normalize("[fe80::1%wlan0]:443 $fp")
        }
    }

    @Test fun buildsArtiTomlWithoutControlPortOrSensitiveLogs() {
        val settings = TorSettings(enabled = true, transport = TorTransportMode.BRIDGE, bridgesText = "192.0.2.10:443 $fp")
        val toml = settings.toArtiToml("/data/user/0/app/arti/state", "/data/user/0/app/arti/cache")
        assertTrue(toml.contains("socks_listen = \"127.0.0.1:9150\""))
        assertTrue(toml.contains("log_sensitive_information = false"))
        assertTrue(toml.contains("bridges = [\"Bridge 192.0.2.10:443 \$${fp}\"]"))
        assertTrue(toml.contains("allow_running_as_root = false"))
        assertFalse(toml.contains("control_port"))
    }

    @Test fun snowflakeUsesTorProjectDefaultsAndRegistersAllProtocolsWithOneHelper() {
        val settings = TorSettings(enabled = true, transport = TorTransportMode.SNOWFLAKE)
        val toml = settings.toArtiToml("/data/user/0/app/arti/state", "/data/user/0/app/arti/cache", "/data/app/lib/liblyrebird.so")
        assertTrue(toml.contains("bridges.transports"))
        assertTrue(toml.contains("protocols = [\"obfs4\", \"snowflake\", \"webtunnel\"]"))
        assertTrue(toml.contains("path = \"/data/app/lib/liblyrebird.so\""))
        assertTrue(toml.contains("Bridge snowflake 192.0.2.3:80"))
        assertTrue(toml.contains("url=https://1098762253.rsc.cdn77.org/"))
    }

    @Test fun pluggableTransportRequiresPackagedHelperPath() {
        assertThrows(IllegalArgumentException::class.java) {
            TorSettings(enabled = true, transport = TorTransportMode.OBFS4,
                bridgesText = "obfs4 192.0.2.10:443 $fp cert=$obfsCert iat-mode=0")
                .toArtiToml("/state", "/cache")
        }
    }

    @Test fun proxyCredentialsAreValidatedButNeverWrittenIntoArtiToml() {
        val proxyUri = "socks5://test-user-token-123456:test-password-token-123456789@127.0.0.1:18080"
        assertEquals(proxyUri, TorSettings.validateOutboundProxyUri(proxyUri))
        val toml = TorSettings(enabled = true, mode = TorConnectionMode.PROXY_TO_TOR)
            .toArtiToml("/data/user/0/app/arti/state", "/data/user/0/app/arti/cache")
        assertFalse(toml.contains("outbound_proxy"))
        assertFalse(toml.contains("test-user-token"))
        assertFalse(toml.contains("test-password-token"))
    }

    @Test fun rejectsUnauthenticatedOrNonLoopbackArtiOutboundProxy() {
        assertThrows(IllegalArgumentException::class.java) {
            TorSettings.validateOutboundProxyUri("socks5://127.0.0.1:18080")
        }
        assertThrows(IllegalArgumentException::class.java) {
            TorSettings.validateOutboundProxyUri("socks5://test-user-token-123456:test-password-token-123456789@192.0.2.10:18080")
        }
    }
}
