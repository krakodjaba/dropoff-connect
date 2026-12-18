package digital.dropoff.mobile.diagnostics

import digital.dropoff.mobile.security.LocalProxyCredentials
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.charset.StandardCharsets

/**
 * Reads Xray expvars through a session-authenticated loopback SOCKS inbound.
 * The metrics handler is registered as an internal Xray outbound tag; no unauthenticated
 * HTTP listener is opened on localhost.
 */
class XrayMetricsClient(initialCredentials: LocalProxyCredentials? = null) {
    data class Snapshot(val uploadBytes: Long, val downloadBytes: Long)

    @Volatile private var credentials: LocalProxyCredentials? = initialCredentials

    fun setCredentials(value: LocalProxyCredentials?) {
        credentials = value
    }

    fun read(): Snapshot? {
        val session = credentials ?: return null
        Socket().use { socket ->
            socket.connect(InetSocketAddress("127.0.0.1", session.port), CONNECT_TIMEOUT_MS)
            socket.soTimeout = READ_TIMEOUT_MS
            val input = BufferedInputStream(socket.getInputStream())
            val output = socket.getOutputStream()

            negotiateSocks5(input, output, session)
            output.write(
                byteArrayOf(
                    0x05, 0x01, 0x00, 0x01,
                    127.toByte(), 0, 0, 1,
                    0, 80, // HTTP destination port is routed to Xray's internal metrics outbound.
                ),
            )
            output.flush()
            readSocksReply(input)

            val request = (
                "GET /debug/vars HTTP/1.1\r\n" +
                    "Host: 127.0.0.1\r\n" +
                    "Accept: application/json\r\n" +
                    "Connection: close\r\n\r\n"
                ).toByteArray(StandardCharsets.US_ASCII)
            output.write(request)
            output.flush()

            val response = readHttpResponse(input)
            val parsed = XrayMetricsParser.parse(response.toString(Charsets.UTF_8))
            return Snapshot(parsed.uploadBytes, parsed.downloadBytes)
        }
    }

    private fun negotiateSocks5(input: InputStream, output: java.io.OutputStream, credentials: LocalProxyCredentials) {
        output.write(byteArrayOf(0x05, 0x01, 0x02))
        output.flush()
        check(readUnsignedByte(input) == 0x05 && readUnsignedByte(input) == 0x02) {
            "Metrics SOCKS listener did not select username/password authentication"
        }

        val username = credentials.username.toByteArray(StandardCharsets.US_ASCII)
        val password = credentials.password.toByteArray(StandardCharsets.US_ASCII)
        require(username.size in 1..255 && password.size in 1..255) { "Invalid metrics SOCKS credentials length" }
        output.write(byteArrayOf(0x01, username.size.toByte()))
        output.write(username)
        output.write(password.size)
        output.write(password)
        output.flush()
        check(readUnsignedByte(input) == 0x01 && readUnsignedByte(input) == 0x00) {
            "Metrics SOCKS authentication was rejected"
        }
    }

    private fun readSocksReply(input: InputStream) {
        check(readUnsignedByte(input) == 0x05) { "Invalid metrics SOCKS response version" }
        val reply = readUnsignedByte(input)
        check(reply == 0x00) { "Metrics SOCKS CONNECT failed with reply=$reply" }
        check(readUnsignedByte(input) == 0x00) { "Invalid metrics SOCKS reserved byte" }
        when (val addressType = readUnsignedByte(input)) {
            0x01 -> repeat(4) { readUnsignedByte(input) }
            0x04 -> repeat(16) { readUnsignedByte(input) }
            0x03 -> repeat(readUnsignedByte(input)) { readUnsignedByte(input) }
            else -> error("Unknown metrics SOCKS address type: $addressType")
        }
        readUnsignedByte(input)
        readUnsignedByte(input)
    }

    private fun readHttpResponse(input: InputStream): ByteArray {
        val headers = ByteArrayOutputStream()
        var matched = 0
        val delimiter = byteArrayOf(13, 10, 13, 10)
        while (matched < delimiter.size) {
            val value = input.read()
            check(value >= 0) { "Metrics HTTP response ended before headers completed" }
            headers.write(value)
            matched = when {
                value == (delimiter[matched].toInt() and 0xff) -> matched + 1
                value == 13 -> 1
                else -> 0
            }
            check(headers.size() <= MAX_HEADER_BYTES) { "Metrics HTTP headers exceed size limit" }
        }

        val headerText = headers.toByteArray().toString(Charsets.UTF_8)
        val lines = headerText.split("\r\n")
        val statusCode = lines.firstOrNull()?.split(' ')?.getOrNull(1)?.toIntOrNull()
            ?: error("Invalid metrics HTTP status line")
        check(statusCode == 200) { "Metrics HTTP endpoint returned status $statusCode" }
        val responseHeaders = lines.drop(1).mapNotNull { line ->
            val separator = line.indexOf(':')
            if (separator <= 0) null else line.substring(0, separator).trim().lowercase() to
                line.substring(separator + 1).trim()
        }.toMap()

        val body = when {
            responseHeaders["transfer-encoding"]?.contains("chunked", ignoreCase = true) == true ->
                readChunkedBody(input)
            responseHeaders["content-length"]?.toLongOrNull() != null -> {
                val length = requireNotNull(responseHeaders["content-length"]?.toLongOrNull())
                require(length in 0..MAX_BODY_BYTES.toLong()) { "Xray metrics response exceeds size limit" }
                readExactly(input, length.toInt())
            }
            else -> readUntilEof(input)
        }
        require(body.size <= MAX_BODY_BYTES) { "Xray metrics response exceeds size limit" }
        return body
    }

    private fun readChunkedBody(input: InputStream): ByteArray {
        val output = ByteArrayOutputStream()
        while (true) {
            val sizeLine = readCrlfLine(input)
            val size = sizeLine.substringBefore(';').trim().toLongOrNull(16)
                ?: error("Invalid chunked metrics response")
            if (size == 0L) {
                while (readCrlfLine(input).isNotEmpty()) Unit
                break
            }
            require(size >= 0 && output.size().toLong() + size <= MAX_BODY_BYTES) {
                "Xray metrics response exceeds size limit"
            }
            output.write(readExactly(input, size.toInt()))
            check(readUnsignedByte(input) == 13 && readUnsignedByte(input) == 10) {
                "Invalid chunk delimiter in metrics response"
            }
        }
        return output.toByteArray()
    }

    private fun readCrlfLine(input: InputStream): String {
        val output = ByteArrayOutputStream()
        var previous = -1
        while (true) {
            val value = readUnsignedByte(input)
            if (previous == 13 && value == 10) break
            if (previous >= 0) output.write(previous)
            previous = value
            check(output.size() <= 8_192) { "Metrics HTTP line exceeds size limit" }
        }
        return output.toByteArray().toString(Charsets.US_ASCII)
    }

    private fun readExactly(input: InputStream, length: Int): ByteArray {
        val output = ByteArray(length)
        var offset = 0
        while (offset < length) {
            val count = input.read(output, offset, length - offset)
            check(count > 0) { "Truncated metrics HTTP response" }
            offset += count
        }
        return output
    }

    private fun readUntilEof(input: InputStream): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(8_192)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            require(output.size() + count <= MAX_BODY_BYTES) { "Xray metrics response exceeds size limit" }
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }

    private fun readUnsignedByte(input: InputStream): Int =
        input.read().also { check(it >= 0) { "Unexpected EOF in metrics SOCKS/HTTP response" } }

    private companion object {
        const val CONNECT_TIMEOUT_MS = 700
        const val READ_TIMEOUT_MS = 1_500
        const val MAX_HEADER_BYTES = 16_384
        const val MAX_BODY_BYTES = 1_048_576
    }
}

/** Deterministic parser: only the TUN inbound is counted, never every chain hop. */
object XrayMetricsParser {
    data class Snapshot(val uploadBytes: Long, val downloadBytes: Long)

    fun parse(body: String): Snapshot {
        require(body.toByteArray(Charsets.UTF_8).size <= MAX_BODY_BYTES) { "Xray metrics response exceeds size limit" }
        val counters = Counters()
        walk(JSONObject(body), "", counters)
        return Snapshot(counters.upload, counters.download)
    }

    private fun walk(value: Any?, path: String, counters: Counters) {
        when (value) {
            is JSONObject -> {
                val keys = value.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    walk(value.opt(key), if (path.isEmpty()) key else "$path.$key", counters)
                }
            }
            is JSONArray -> for (i in 0 until value.length()) walk(value.opt(i), "$path[$i]", counters)
            is Number -> {
                val normalized = path.lowercase()
                // Xray expvars expose stats.inbound.<tag>.{uplink,downlink};
                // older wrappers / fixtures may expose the expanded ...traffic... form.
                // Count only the TUN inbound: summing outbound hops double-counts chains.
                val isTunInbound = normalized.contains("stats.inbound.dropoff-tun.") ||
                    normalized.contains("inbound.dropoff-tun.traffic.")
                if (!isTunInbound) return
                val amount = value.toLong().coerceAtLeast(0L)
                when {
                    normalized.endsWith(".uplink") -> counters.upload = saturatingAdd(counters.upload, amount)
                    normalized.endsWith(".downlink") -> counters.download = saturatingAdd(counters.download, amount)
                }
            }
        }
    }

    private fun saturatingAdd(left: Long, right: Long): Long =
        if (Long.MAX_VALUE - left < right) Long.MAX_VALUE else left + right

    private class Counters(var upload: Long = 0L, var download: Long = 0L)

    private const val MAX_BODY_BYTES = 1_048_576
}
