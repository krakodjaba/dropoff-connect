package digital.dropoff.mobile.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LocalProxySecurityPolicyTest {
    @Test fun createsUniqueEphemeralPortsAndCredentials() {
        val first = LocalProxySecurityPolicy.createSession()
        val second = LocalProxySecurityPolicy.createSession(setOf(first.port))

        assertTrue(first.port in 1024..65535)
        assertTrue(second.port in 1024..65535)
        assertNotEquals(first.port, second.port)
        assertNotEquals(first.username, second.username)
        assertNotEquals(first.password, second.password)
        assertEquals(24, first.username.length) // 18 bytes, URL-safe base64 without padding
        assertEquals(43, first.password.length) // 32 bytes, URL-safe base64 without padding
    }

    @Test fun credentialsAreUrlSafeAndRedactedFromStringRepresentation() {
        val credentials = LocalProxySecurityPolicy.createSession()
        val uri = credentials.toSocks5Uri()
        assertTrue(uri.startsWith("socks5://"))
        assertTrue(uri.endsWith("@127.0.0.1:${credentials.port}"))
        assertTrue(credentials.toString().contains("<redacted>"))
        assertTrue(!credentials.toString().contains(credentials.password))
    }

    @Test fun createSessionForExistingPortGeneratesEphemeralCredentials() {
        val port = LocalProxySecurityPolicy.allocateLoopbackPort()
        val credentials = LocalProxySecurityPolicy.createSession(port)
        assertEquals(port, credentials.port)
        assertTrue(credentials.username.length >= 20)
        assertTrue(credentials.password.length >= 40)
    }

    @Test fun createSessionRejectsExcludedOrInvalidExistingPort() {
        val port = LocalProxySecurityPolicy.allocateLoopbackPort()
        org.junit.Assert.assertThrows(IllegalArgumentException::class.java) {
            LocalProxySecurityPolicy.createSession(port, setOf(port))
        }
        org.junit.Assert.assertThrows(IllegalArgumentException::class.java) {
            LocalProxySecurityPolicy.createSession(80)
        }
    }

    @Test fun allocatorHonorsExcludedPorts() {
        val excluded = (1..8).map { LocalProxySecurityPolicy.allocateLoopbackPort() }.toSet()
        val allocated = LocalProxySecurityPolicy.allocateLoopbackPort(excluded)
        assertTrue(allocated !in excluded)
    }
}
