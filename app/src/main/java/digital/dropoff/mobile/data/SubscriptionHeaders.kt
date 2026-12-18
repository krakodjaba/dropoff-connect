package digital.dropoff.mobile.data

import java.util.Base64
import java.util.Locale

/** Pure parser shared by Remnawave and 3x-ui HTTP subscription responses. */
object SubscriptionHeaders {
    fun parse(source: Map<String, String?>): SubscriptionMetadata {
        val headers = source.entries.associate { it.key.lowercase(Locale.ROOT) to it.value }
        val usage = parseUserInfo(headers["subscription-userinfo"])
        return SubscriptionMetadata(
            title = decodeAdvisory(headers["profile-title"]),
            uploadBytes = usage["upload"],
            downloadBytes = usage["download"],
            totalBytes = usage["total"],
            expiresAtEpochSeconds = usage["expire"]?.takeIf { it > 0L },
            updateIntervalHours = headers["profile-update-interval"]?.toIntOrNull()?.takeIf { it > 0 },
            supportUrl = headers["support-url"]?.takeIf { it.startsWith("https://", true) },
            webPageUrl = headers["profile-web-page-url"]?.takeIf { it.startsWith("https://", true) },
            refillAtEpochSeconds = headers["subscription-refill-date"]?.toLongOrNull()?.takeIf { it > 0L },
            announce = decodeAdvisory(headers["announce"]),
            hwidActive = headers["x-hwid-active"].equals("true", true),
            hwidLimit = headers["x-hwid-limit"].equals("true", true),
            hwidNotSupported = headers["x-hwid-not-supported"].equals("true", true),
            hwidLimitReached = headers["x-hwid-max-devices-reached"].equals("true", true),
        )
    }

    fun parseUserInfo(value: String?): Map<String, Long> {
        if (value.isNullOrBlank()) return emptyMap()
        return value.split(';').mapNotNull { item ->
            val parts = item.trim().split('=', limit = 2)
            if (parts.size != 2) return@mapNotNull null
            val key = parts[0].trim().lowercase(Locale.ROOT)
            val number = parts[1].trim().toLongOrNull() ?: return@mapNotNull null
            if (key in USER_INFO_FIELDS && number >= 0L) key to number else null
        }.toMap()
    }

    private fun decodeAdvisory(raw: String?): String? {
        val value = raw?.trim()?.takeIf { it.isNotBlank() } ?: return null
        val explicitlyEncoded = value.startsWith("base64:", ignoreCase = true)
        val candidate = if (explicitlyEncoded) value.substringAfter(':') else value
        val looksLikeBareBase64 = !explicitlyEncoded && candidate.length >= 8 &&
            candidate.length % 4 == 0 && candidate.matches(Regex("[A-Za-z0-9+/]+={0,2}"))
        if (!explicitlyEncoded && !looksLikeBareBase64) return value.take(MAX_ADVISORY_LENGTH)
        return runCatching {
            val decoded = String(Base64.getDecoder().decode(candidate), Charsets.UTF_8)
            if (decoded.any { it.isISOControl() && it !in "\t\r\n" }) {
                if (explicitlyEncoded) null else value.take(MAX_ADVISORY_LENGTH)
            } else decoded.take(MAX_ADVISORY_LENGTH)
        }.getOrElse { if (explicitlyEncoded) null else value.take(MAX_ADVISORY_LENGTH) }
    }

    private val USER_INFO_FIELDS = setOf("upload", "download", "total", "expire")
    private const val MAX_ADVISORY_LENGTH = 2048
}
