package digital.dropoff.mobile.data

import org.junit.Assert.*
import org.junit.Test
import java.util.Base64

class SubscriptionHeadersTest {
    @Test fun parsesThreeXUiUsageAndExpiry() {
        val meta = SubscriptionHeaders.parse(
            mapOf("Subscription-Userinfo" to "upload=1024; download=2048; total=1048576; expire=1893456000"),
        )
        assertEquals(1024L, meta.uploadBytes)
        assertEquals(2048L, meta.downloadBytes)
        assertEquals(3072L, meta.usedBytes)
        assertEquals(1048576L, meta.totalBytes)
        assertEquals(1893456000L, meta.expiresAtEpochSeconds)
    }

    @Test fun parsesRemnawaveHwidDenialAndAnnouncement() {
        val announcement = "Лимит устройств исчерпан"
        val encoded = Base64.getEncoder().encodeToString(announcement.toByteArray(Charsets.UTF_8))
        val meta = SubscriptionHeaders.parse(
            mapOf(
                "X-HWID-Active" to "true",
                "X-HWID-Max-Devices-Reached" to "true",
                "announce" to "base64:$encoded",
                "Profile-Title" to "base64:RHJvcE9GRiBQcm8=",
                "Profile-Update-Interval" to "12",
            ),
        )
        assertTrue(meta.hwidActive)
        assertTrue(meta.hwidLimitReached)
        assertEquals(announcement, meta.announce)
        assertEquals("DropOFF Pro", meta.title)
        assertEquals(12, meta.updateIntervalHours)
    }

    @Test fun decodesBareBase64TitleButKeepsPlainText() {
        val meta = SubscriptionHeaders.parse(
            mapOf("Profile-Title" to "RHJvcE9GRiBQcm8=", "Announce" to "Server maintenance"),
        )
        assertEquals("DropOFF Pro", meta.title)
        assertEquals("Server maintenance", meta.announce)
    }


    @Test fun parsesRemnawaveRefillAndWebPageHeaders() {
        val meta = SubscriptionHeaders.parse(
            mapOf(
                "Profile-Web-Page-Url" to "https://sub.example.test/profile/abc",
                "Subscription-Refill-Date" to "1801305600",
                "Subscription-Userinfo" to "upload=0; download=12345678; total=0; expire=0",
            ),
        )
        assertEquals("https://sub.example.test/profile/abc", meta.webPageUrl)
        assertEquals(1801305600L, meta.refillAtEpochSeconds)
        assertEquals(0L, meta.totalBytes)
        assertNull(meta.expiresAtEpochSeconds)
    }

    @Test fun ignoresMalformedAndNegativeUsageValues() {
        val parsed = SubscriptionHeaders.parse(
            mapOf("subscription-userinfo" to "upload=-1;download=nope;total=99;expire=0;other=123"),
        )
        assertNull(parsed.uploadBytes)
        assertNull(parsed.downloadBytes)
        assertEquals(99L, parsed.totalBytes)
        assertNull(parsed.expiresAtEpochSeconds)
    }
}
