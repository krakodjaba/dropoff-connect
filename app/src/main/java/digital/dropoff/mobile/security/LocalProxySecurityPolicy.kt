package digital.dropoff.mobile.security

import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.security.SecureRandom
import java.util.Base64

/**
 * Ephemeral credentials for the private Xray SOCKS underlay used by Proxy → Tor.
 * Secrets are generated for one VPN start, are never persisted, and are redacted
 * from toString() to make accidental diagnostic logging less dangerous.
 */
class LocalProxyCredentials(
    val port: Int,
    val username: String,
    val password: String,
) {
    init {
        require(port in 1024..65535) { "Local proxy port is outside the valid range" }
        require(TOKEN.matches(username)) { "Invalid local proxy username token" }
        require(TOKEN.matches(password)) { "Invalid local proxy password token" }
    }

    fun toSocks5Uri(): String = "socks5://$username:$password@127.0.0.1:$port"

    override fun toString(): String = "LocalProxyCredentials(port=$port, credentials=<redacted>)"

    private companion object {
        val TOKEN = Regex("^[A-Za-z0-9_-]{20,64}$")
    }
}

object LocalProxySecurityPolicy {
    private val random = SecureRandom()

    /**
     * Reserves an OS-selected loopback port briefly, then releases it for Xray/Arti.
     * This has a small bind race; consumers must fail closed if the subsequent bind fails.
     */
    fun allocateLoopbackPort(excludingPorts: Set<Int> = emptySet()): Int {
        repeat(32) {
            val socket = ServerSocket()
            try {
                socket.reuseAddress = false
                socket.bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0))
                val port = socket.localPort
                if (port in 1024..65535 && port !in excludingPorts) return port
            } finally {
                socket.close()
            }
        }
        throw IllegalStateException("Unable to allocate a unique loopback port")
    }

    /** Creates 144-bit username and 256-bit password tokens, URL-safe and without padding. */
    fun createSession(excludingPorts: Set<Int> = emptySet()): LocalProxyCredentials = createSession(
        port = allocateLoopbackPort(excludingPorts),
        excludingPorts = excludingPorts,
    )

    /** Creates authenticated credentials for a port already selected by the caller. */
    fun createSession(port: Int, excludingPorts: Set<Int> = emptySet()): LocalProxyCredentials {
        require(port in 1024..65535 && port !in excludingPorts) {
            "Local proxy port is invalid or collides with another session endpoint"
        }
        return LocalProxyCredentials(
            port = port,
            username = randomToken(18),
            password = randomToken(32),
        )
    }

    private fun randomToken(bytes: Int): String {
        val value = ByteArray(bytes)
        random.nextBytes(value)
        return Base64.getUrlEncoder().withoutPadding().encodeToString(value)
    }
}
