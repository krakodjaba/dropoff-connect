package digital.dropoff.mobile.security

import java.util.Base64
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.PBEKeySpec

/** PBKDF2-HMAC-SHA256 verifier. The verifier and salt are stored only inside SecureStore. */
object GuardPinPolicy {
    const val MIN_LENGTH = 6
    private const val ITERATIONS = 210_000
    private const val KEY_BITS = 256

    data class Verifier(val salt: String, val hash: String)

    fun create(pin: String): Verifier {
        validate(pin)
        val salt = ByteArray(16).also(SecureRandom()::nextBytes)
        val hash = derive(pin, salt)
        return Verifier(
            Base64.getEncoder().withoutPadding().encodeToString(salt),
            Base64.getEncoder().withoutPadding().encodeToString(hash),
        )
    }

    fun verify(pin: String, verifier: Verifier): Boolean {
        if (!pin.matches(Regex("^[0-9]{6,12}$"))) return false
        return runCatching {
            val salt = Base64.getDecoder().decode(verifier.salt)
            val expected = Base64.getDecoder().decode(verifier.hash)
            MessageDigest.isEqual(expected, derive(pin, salt))
        }.getOrDefault(false)
    }

    fun validate(pin: String) {
        require(pin.matches(Regex("^[0-9]{6,12}$"))) { "PIN должен содержать от 6 до 12 цифр" }
        require(pin.toSet().size >= 3) { "PIN слишком простой: используй минимум три разные цифры" }
        require(!pin.matches(Regex("^(\\d)\\1+$"))) { "PIN не должен состоять из одной повторяющейся цифры" }
    }

    private fun derive(pin: String, salt: ByteArray): ByteArray {
        val spec = PBEKeySpec(pin.toCharArray(), salt, ITERATIONS, KEY_BITS)
        return try {
            SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
        }
    }
}
