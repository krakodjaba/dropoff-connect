package digital.dropoff.mobile.diagnostics

import android.content.Context
import android.os.Process as AndroidProcess
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.TimeUnit

data class RuntimeLogsSnapshot(
    val appLog: String,
    val artiLog: String,
    val logcat: String,
    val logcatStatus: String,
)

object RuntimeLogStore {
    private const val LOG_DIRECTORY = "logs"
    private const val LOG_FILE = "dropoff-runtime.log"
    private const val MAX_FILE_BYTES = 512 * 1024L
    private const val MAX_LOGCAT_BYTES = 256 * 1024
    private const val MAX_ARTI_LOG_BYTES = 512 * 1024
    private const val MAX_LINES = 400
    private const val TAG = "DropOffRuntime"

    private val urlPattern = Regex("(?i)(https?://|vless://|vmess://|trojan://|ss://|socks5?://|hysteria2?://)[^\\s\\\"']+")
    private val authorizationPattern = Regex("(?i)\\b(authorization|proxy-authorization)(\\s*[:=]\\s*)(?:bearer|basic)\\s+[^\\s,;]+")
    private val secretPattern = Regex("(?i)\\b(access[_-]?token|refresh[_-]?token|client[_-]?secret|token|password|passwd|secret|uuid|shortuuid|private[_-]?key|authorization)(\\s*[:=]\\s*)[^\\s,;]+")
    private val dateFormat = ThreadLocal.withInitial {
        SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", Locale.ROOT)
    }

    @Synchronized
    fun append(context: Context, level: String, source: String, message: String) {
        val safeLevel = level.uppercase(Locale.ROOT).take(8).ifBlank { "INFO" }
        val safeSource = source.replace(Regex("[^A-Za-z0-9_.-]"), "_").take(32).ifBlank { "App" }
        val safeMessage = redact(message).replace(Regex("[\\r\\n]+"), " ").take(1_200)
        val line = "${dateFormat.get().format(Date())} [$safeLevel] [$safeSource] $safeMessage"
        val app = context.applicationContext
        try {
            val directory = File(app.filesDir, LOG_DIRECTORY)
            if (!directory.exists() && !directory.mkdirs()) {
                throw IllegalStateException("Unable to create private log directory")
            }
            val file = File(directory, LOG_FILE)
            val bytes = (line + "\n").toByteArray(Charsets.UTF_8)
            if (file.exists() && file.length() + bytes.size > MAX_FILE_BYTES) rotate(directory, file)
            FileOutputStream(file, true).use { it.write(bytes) }
        } catch (error: Exception) {
            Log.e(TAG, "Unable to persist application log", error)
        }

        val priority = when (safeLevel) {
            "ERROR", "FATAL" -> Log.ERROR
            "WARN", "WARNING" -> Log.WARN
            "DEBUG" -> Log.DEBUG
            else -> Log.INFO
        }
        Log.println(priority, "DROP//OFF/$safeSource", safeMessage)
    }

    fun read(context: Context): RuntimeLogsSnapshot {
        val app = context.applicationContext
        val directory = File(app.filesDir, LOG_DIRECTORY)
        val appLog = readRotatedLogs(directory)
        val artiFile = File(app.noBackupFilesDir, "arti/arti.log")
        val artiLog = readTail(artiFile)
            .ifBlank { "Arti log is not present. Arti has not written a log in this session." }
        val logcatResult = readOwnProcessLogcat(app)
        return RuntimeLogsSnapshot(
            appLog = appLog.ifBlank { "Application log is empty." },
            artiLog = redact(artiLog),
            logcat = logcatResult.first,
            logcatStatus = logcatResult.second,
        )
    }

    @Synchronized
    fun clearApplicationLog(context: Context) {
        val directory = File(context.applicationContext.filesDir, LOG_DIRECTORY)
        listOf(LOG_FILE, "$LOG_FILE.1", "$LOG_FILE.2").forEach { name ->
            val file = File(directory, name)
            if (file.exists() && !file.delete()) {
                throw IllegalStateException("Unable to delete private log file: $name")
            }
        }
    }

    fun redact(value: String): String {
        val withoutUrls = urlPattern.replace(value) { "[redacted-url]" }
        val withoutAuthorization = authorizationPattern.replace(withoutUrls) { match ->
            "${match.groupValues[1]}=[redacted]"
        }
        return secretPattern.replace(withoutAuthorization) { match ->
            "${match.groupValues[1]}=[redacted]"
        }
    }

    private fun rotate(directory: File, current: File) {
        val second = File(directory, "$LOG_FILE.2")
        val first = File(directory, "$LOG_FILE.1")
        if (second.exists()) check(second.delete()) { "Unable to rotate old application log" }
        if (first.exists()) check(first.renameTo(second)) { "Unable to rotate application log backup" }
        check(current.renameTo(first)) { "Unable to rotate current application log" }
    }

    private fun readRotatedLogs(directory: File): String {
        val files = listOf(File(directory, "$LOG_FILE.2"), File(directory, "$LOG_FILE.1"), File(directory, LOG_FILE))
            .filter { it.isFile }
        if (files.isEmpty()) return ""
        val lines = mutableListOf<String>()
        files.forEach { file ->
            runCatching { file.readLines(Charsets.UTF_8) }.getOrNull()?.let(lines::addAll)
        }
        return lines.takeLast(MAX_LINES).joinToString("\n").let(::redact)
    }

    private fun readTail(file: File): String {
        if (!file.isFile) return ""
        return runCatching {
            java.io.RandomAccessFile(file, "r").use { input ->
                val length = input.length()
                val start = (length - MAX_ARTI_LOG_BYTES).coerceAtLeast(0L)
                input.seek(start)
                val bytes = ByteArray((length - start).toInt())
                input.readFully(bytes)
                val lines = bytes.toString(Charsets.UTF_8).lineSequence()
                    .let { sequence -> if (start > 0) sequence.drop(1) else sequence }
                    .toList()
                lines.takeLast(MAX_LINES).joinToString("\n")
            }
        }.getOrDefault("Unable to read ${file.name}")
    }

    private fun readOwnProcessLogcat(context: Context): Pair<String, String> {
        val directory = File(context.applicationContext.filesDir, LOG_DIRECTORY)
        if (!directory.exists() && !directory.mkdirs()) {
            return "Logcat is unavailable: private log directory could not be created." to
                "Unavailable — app-private temporary storage could not be created."
        }
        val capture = runCatching { File.createTempFile("dropoff-logcat-", ".tmp", directory) }
            .getOrElse { error ->
                return "Logcat is unavailable: ${error.javaClass.simpleName}: ${error.message.orEmpty()}" to
                    "Unavailable — app-private temporary storage could not be created."
            }
        var process: Process? = null
        return try {
            process = ProcessBuilder(
                "/system/bin/logcat",
                "-d",
                "--pid=${AndroidProcess.myPid()}",
                "-t",
                MAX_LINES.toString(),
            ).redirectErrorStream(true).redirectOutput(capture).start()

            if (!process.waitFor(3, TimeUnit.SECONDS)) {
                process.destroy()
                if (!process.waitFor(500, TimeUnit.MILLISECONDS)) {
                    process.destroyForcibly()
                    process.waitFor(500, TimeUnit.MILLISECONDS)
                }
                return "Logcat read timed out." to "Unavailable — logcat did not exit within 3 seconds."
            }

            val safe = redact(readBoundedTail(capture, MAX_LOGCAT_BYTES))
            when {
                process.exitValue() != 0 -> safe.ifBlank { "Logcat returned exit code ${process.exitValue()}." } to
                    "Unavailable — Android restricted access to this process log."
                safe.isBlank() -> "No current-process logcat entries." to
                    "No entries returned. The OS may filter app log access."
                else -> safe to
                    "PID ${AndroidProcess.myPid()} only · ${safe.lineSequence().count()} lines · system-wide logs are not requested."
            }
        } catch (error: Exception) {
            process?.destroyForcibly()
            "Logcat read failed: ${error.javaClass.simpleName}: ${error.message.orEmpty()}" to
                "Unavailable — ${error.javaClass.simpleName}."
        } finally {
            if (capture.exists()) capture.delete()
        }
    }

    private fun readBoundedTail(file: File, maxBytes: Int): String {
        if (!file.isFile) return ""
        java.io.RandomAccessFile(file, "r").use { input ->
            val start = (input.length() - maxBytes).coerceAtLeast(0L)
            input.seek(start)
            val bytes = ByteArray((input.length() - start).toInt())
            input.readFully(bytes)
            return bytes.toString(Charsets.UTF_8).let { text ->
                if (start > 0) text.substringAfter('\n', "") else text
            }
        }
    }
}
