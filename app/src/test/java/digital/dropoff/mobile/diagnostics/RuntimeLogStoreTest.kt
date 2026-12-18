package digital.dropoff.mobile.diagnostics

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RuntimeLogStoreTest {
    @Test
    fun redactsSubscriptionAndProxyUrls() {
        val input = "Loaded vless://uuid@node.example:443?security=reality and https://panel.example/sub"
        val output = RuntimeLogStore.redact(input)
        assertFalse(output.contains("vless://"))
        assertFalse(output.contains("https://"))
        assertTrue(output.contains("[redacted-url]"))
    }

    @Test
    fun redactsCredentialAssignmentsCaseInsensitively() {
        val input = """password=supersecret TOKEN:abc123 privateKey=deadbeef client_secret=clientsecret access_token=accesstoken"""
        val output = RuntimeLogStore.redact(input)
        assertFalse(output.contains("supersecret"))
        assertFalse(output.contains("abc123"))
        assertFalse(output.contains("deadbeef"))
        assertFalse(output.contains("clientsecret"))
        assertFalse(output.contains("accesstoken"))
        assertTrue(output.contains("password=[redacted]"))
    }

    @Test
    fun redactsBearerAndBasicAuthorizationHeaders() {
        val input = "Authorization: Bearer bearer-secret Proxy-Authorization=Basic basic-secret"
        val output = RuntimeLogStore.redact(input)
        assertFalse(output.contains("bearer-secret"))
        assertFalse(output.contains("basic-secret"))
        assertTrue(output.contains("Authorization=[redacted]"))
    }
}
