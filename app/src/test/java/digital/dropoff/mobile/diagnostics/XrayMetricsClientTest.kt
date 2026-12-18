package digital.dropoff.mobile.diagnostics

import digital.dropoff.mobile.security.LocalProxyCredentials
import java.io.BufferedInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class XrayMetricsClientTest {
    @Test
    fun readsMetricsThroughAuthenticatedSocksSession() {
        val credentials = LocalProxyCredentials(
            port = 0x7fff,
            username = "metrics-user-token-123456",
            password = "metrics-password-token-123456789",
        )
        val server = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
        val failure = AtomicReference<Throwable?>()
        val json = """{"stats":{"inbound":{"dropoff-tun":{"uplink":1234,"downlink":5678}}}}"""
        val worker = Thread {
            try {
                server.accept().use { socket ->
                    val input = BufferedInputStream(socket.getInputStream())
                    val output = socket.getOutputStream()

                    assertEquals(5, readByte(input))
                    assertEquals(1, readByte(input))
                    assertEquals(2, readByte(input))
                    output.write(byteArrayOf(5, 2))
                    output.flush()

                    assertEquals(1, readByte(input))
                    val userLength = readByte(input)
                    val username = readExactly(input, userLength).toString(StandardCharsets.US_ASCII)
                    val passwordLength = readByte(input)
                    val password = readExactly(input, passwordLength).toString(StandardCharsets.US_ASCII)
                    assertEquals(credentials.username, username)
                    assertEquals(credentials.password, password)
                    output.write(byteArrayOf(1, 0))
                    output.flush()

                    assertEquals(5, readByte(input))
                    assertEquals(1, readByte(input))
                    assertEquals(0, readByte(input))
                    assertEquals(1, readByte(input))
                    assertEquals(127, readByte(input))
                    assertEquals(0, readByte(input))
                    assertEquals(0, readByte(input))
                    assertEquals(1, readByte(input))
                    assertEquals(0, readByte(input))
                    assertEquals(80, readByte(input))
                    // SOCKS5 success, IPv4 bind address 127.0.0.1:8080.
                    output.write(byteArrayOf(5, 0, 0, 1, 127, 0, 0, 1, 0x1f, 0x90.toByte()))
                    output.flush()

                    val request = readHttpHeaders(input)
                    assertTrue(request.startsWith("GET /debug/vars HTTP/1.1"))
                    assertTrue(request.contains("Connection: close", ignoreCase = true))

                    val body = json.toByteArray(StandardCharsets.UTF_8)
                    val response = (
                        "HTTP/1.1 200 OK\r\n" +
                            "Content-Type: application/json\r\n" +
                            "Content-Length: ${body.size}\r\n" +
                            "Connection: close\r\n\r\n"
                        ).toByteArray(StandardCharsets.US_ASCII)
                    output.write(response)
                    output.write(body)
                    output.flush()
                }
            } catch (error: Throwable) {
                failure.set(error)
            } finally {
                runCatching { server.close() }
            }
        }
        worker.start()

        // Construct with the ephemeral server port while preserving one-session credentials.
        val session = LocalProxyCredentials(server.localPort, credentials.username, credentials.password)
        val snapshot = XrayMetricsClient(session).read()

        worker.join(5_000)
        server.close()
        failure.get()?.let { throw AssertionError("Fake metrics SOCKS server failed", it) }
        assertEquals(1234L, snapshot?.uploadBytes)
        assertEquals(5678L, snapshot?.downloadBytes)
    }

    private fun readByte(input: java.io.InputStream): Int =
        input.read().also { check(it >= 0) { "Unexpected EOF in test SOCKS stream" } }

    private fun readExactly(input: java.io.InputStream, length: Int): ByteArray {
        val bytes = ByteArray(length)
        var offset = 0
        while (offset < length) {
            val count = input.read(bytes, offset, length - offset)
            check(count > 0) { "Unexpected EOF in test SOCKS stream" }
            offset += count
        }
        return bytes
    }

    private fun readHttpHeaders(input: java.io.InputStream): String {
        val output = java.io.ByteArrayOutputStream()
        var matched = 0
        val delimiter = byteArrayOf(13, 10, 13, 10)
        while (matched < delimiter.size) {
            val value = readByte(input)
            output.write(value)
            matched = when {
                value == (delimiter[matched].toInt() and 0xff) -> matched + 1
                value == 13 -> 1
                else -> 0
            }
        }
        return output.toByteArray().toString(StandardCharsets.UTF_8)
    }
}
