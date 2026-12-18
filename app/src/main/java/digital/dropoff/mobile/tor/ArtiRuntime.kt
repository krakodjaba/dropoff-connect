package digital.dropoff.mobile.tor

import android.content.Context
import android.system.Os
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.TimeUnit

/** Launches the APK-extracted Android PIE executable with app-private XDG/HOME directories. */
class ArtiRuntime(context: Context) {
    private val app = context.applicationContext
    @Volatile private var process: Process? = null
    @Volatile private var processPid: Int? = null
    @Volatile private var lastKnownManagedPids: Set<Int> = emptySet()
    private var logFile: File? = null
    @Volatile private var lastDiagnostic: String = "Not checked"

    @Synchronized fun isBundled(): Boolean {
        val file = packagedBinary()
        if (!file.isFile) {
            lastDiagnostic = "Missing packaged executable: ${file.absolutePath}"
            return false
        }
        if (!file.canExecute()) {
            lastDiagnostic = "Arti executable is not executable in nativeLibraryDir: ${file.absolutePath}"
            return false
        }
        if (file.length() <= 1024 * 1024) {
            lastDiagnostic = "Packaged Arti binary is too small (${file.length()} bytes)"
            return false
        }
        return runCatching {
            validateElf(file)
            lastDiagnostic = "Packaged ELF64/AArch64 Arti found (${file.length()} bytes); runtime launch not yet tested"
            true
        }.getOrElse {
            lastDiagnostic = "Invalid packaged Arti executable: ${it.message}"
            false
        }
    }
    @Synchronized fun isPluggableTransportBundled(): Boolean {
        val file = packagedPluggableTransport()
        if (!file.isFile || !file.canExecute() || file.length() < 256 * 1024) return false
        return runCatching { validateElf(file); true }.getOrDefault(false)
    }

    @Synchronized fun isRunning(): Boolean {
        if (process?.isAlive == true) return true
        val orphanPid = resolveArtiPid() ?: return false
        processPid = orphanPid
        return true
    }
    fun diagnostic(): String = lastDiagnostic

    @Synchronized
    fun start(settings: TorSettings, outboundProxyUri: String? = null): Int {
        settings.validated()
        val validatedOutboundProxyUri = if (settings.mode == TorConnectionMode.PROXY_TO_TOR) {
            TorSettings.validateOutboundProxyUri(
                outboundProxyUri ?: throw IllegalArgumentException("Proxy в†’ Tor requires an authenticated Xray SOCKS underlay"),
            )
        } else {
            require(outboundProxyUri.isNullOrBlank()) { "An Arti outbound proxy is only valid for Proxy в†’ Tor" }
            null
        }
        if (isRunning()) {
            if (process?.isAlive == true) {
                checkSocksReady(settings.socksPort, 1500) { "Arti is running but SOCKS listener is not ready" }
                checkSocksEgress(settings.socksPort, 60_000)
                lastDiagnostic = "Arti SOCKS listener and Tor egress verified"
                return settings.socksPort
            }
            // An Arti child left behind by a previous Service instance must not
            // collide with the new SOCKS listener or be mistaken for a healthy runtime.
            forceStop()
        }

        val binary = packagedBinary()
        require(binary.isFile && binary.canExecute()) {
            "Arti executable missing or not executable in nativeLibraryDir: ${binary.absolutePath}"
        }
        validateElf(binary)
        val ptBinary = if (settings.transport.requiresHelper) {
            packagedPluggableTransport().also { helper ->
                require(helper.isFile && helper.canExecute()) {
                    "Selected ${settings.transport.protocol} transport requires executable Lyrebird helper in nativeLibraryDir: ${helper.absolutePath}"
                }
                require(helper.length() >= 256 * 1024) { "Lyrebird helper is unexpectedly small" }
                validateElf(helper)
            }
        } else null

        val root = File(app.noBackupFilesDir, "arti").apply { mkdirs() }
        // Remove the legacy copied executable from builds that attempted to launch from no_backup.
        listOf(File(root, "arti"), File(root, "arti.new")).filter { it.exists() }.forEach {
            check(it.delete()) { "Unable to remove legacy Arti executable copy: ${it.name}" }
        }
        val configDir = File(root, "config").apply { mkdirs() }
        val dataDir = File(root, "data").apply { mkdirs() }
        val stateDir = File(root, "state").apply { mkdirs() }
        val cacheDir = File(root, "cache").apply { mkdirs() }
        val tmpDir = File(root, "tmp").apply { mkdirs() }
        val xdgStateDir = File(root, "xdg-state").apply { mkdirs() }
        val runtimeDir = File(root, "runtime").apply { mkdirs() }
        listOf(root, configDir, dataDir, stateDir, cacheDir, tmpDir, xdgStateDir, runtimeDir).forEach {
            check(it.isDirectory) { "Cannot create Arti runtime directory: ${it.absolutePath}" }
            Os.chmod(it.absolutePath, 448) // 0700
        }

        val artiEnvironment = linkedMapOf(
            "HOME" to root.absolutePath,
            "XDG_CONFIG_HOME" to configDir.absolutePath,
            "XDG_DATA_HOME" to dataDir.absolutePath,
            "XDG_STATE_HOME" to xdgStateDir.absolutePath,
            "XDG_CACHE_HOME" to cacheDir.absolutePath,
            "XDG_RUNTIME_DIR" to runtimeDir.absolutePath,
            "TMPDIR" to tmpDir.absolutePath,
        )
        val config = File(root, "arti.toml")
        logFile = File(root, "arti.log").apply { writeBytes(byteArrayOf()) }
        config.writeText(settings.toArtiToml(stateDir.absolutePath, cacheDir.absolutePath, ptBinary?.absolutePath), Charsets.UTF_8)
        Os.chmod(config.absolutePath, 384) // 0600
        logFile?.let { Os.chmod(it.absolutePath, 384) }

        // Execute the exact APK-extracted nativeLibraryDir binary. Copying it to no_backup
        // may fail on devices that mount app data with noexec.
        val versionLog = File(root, "arti-version.log")
        val version = ProcessBuilder(binary.absolutePath, "--version")
            .apply { environment().putAll(artiEnvironment) }
            .redirectErrorStream(true)
            .redirectOutput(versionLog)
            .start()
        check(version.waitFor(8, TimeUnit.SECONDS)) {
            version.destroyForcibly()
            "Arti --version timed out"
        }
        if (versionLog.exists()) Os.chmod(versionLog.absolutePath, 384)
        val versionText = runCatching { versionLog.readText().take(2048) }.getOrDefault("")
        check(version.exitValue() == 0) {
            "Arti executable failed to launch from nativeLibraryDir (exit=${version.exitValue()}): ${versionText.take(500)}"
        }

        // Keep one-session proxy credentials out of persistent arti.toml.
        // Arti 2.9.0 forwards channel.outbound_proxy to its managed-PT manager,
        // which sets TOR_PT_PROXY for Lyrebird. This covers both ordinary Arti
        // channels and PT bridge sockets without a second/manual proxy layer.
        val command = mutableListOf(binary.absolutePath, "--config", config.absolutePath, "proxy", "-l", "info")
        if (validatedOutboundProxyUri != null) {
            command += listOf("-o", "channel.outbound_proxy = \"$validatedOutboundProxyUri\"")
        }
        val child = ProcessBuilder(command)
            .apply { environment().putAll(artiEnvironment) }
            .redirectErrorStream(true)
            .redirectOutput(logFile)
            .start()
        lastKnownManagedPids = emptySet()
        process = child
        processPid = resolveArtiPid()
        try {
            checkSocksReady(settings.socksPort, 60_000) {
                val exit = if (child.isAlive) "still running" else "exit=${runCatching { child.exitValue() }.getOrDefault(-1)}"
                "Arti did not open loopback SOCKS listener ($exit). ${readLogTail()}"
            }
            checkSocksEgress(settings.socksPort, 60_000)
            lastDiagnostic = "Arti launched from nativeLibraryDir; loopback SOCKS ready and Tor TCP egress verified"
        } catch (e: InterruptedException) {
            runCatching { forceStop() }.onFailure(e::addSuppressed)
            lastDiagnostic = "Arti startup interrupted; ${readLogTail()}"
            Thread.currentThread().interrupt()
            throw e
        } catch (e: Exception) {
            runCatching { forceStop() }.onFailure(e::addSuppressed)
            lastDiagnostic = "Arti startup failed: ${e.message}; ${readLogTail()}"
            throw IllegalStateException(lastDiagnostic, e)
        }
        return settings.socksPort
    }

    @Synchronized fun stop() {
        val child = process
        val rootPid = processPid ?: resolveArtiPid()?.also { processPid = it }
        val rootIsOurs = rootPid != null && isArtiProcess(rootPid)
        val currentDescendants = if (rootIsOurs && rootPid != null) collectDescendantPids(rootPid) else emptyList()
        val descendants = (lastKnownManagedPids + currentDescendants).toList()
        if (child == null && !rootIsOurs && descendants.isEmpty()) return
        if (descendants.isNotEmpty()) lastKnownManagedPids = descendants.toSet()

        var exited = child == null || !child.isAlive
        if (child != null && child.isAlive) {
            child.destroy()
            exited = runCatching { child.waitFor(4, TimeUnit.SECONDS) }.getOrDefault(false)
            if (!exited || child.isAlive) {
                child.destroyForcibly()
                exited = runCatching { child.waitFor(3, TimeUnit.SECONDS) }.getOrDefault(false)
            }
        } else if (rootIsOurs && rootPid != null) {
            runCatching { android.os.Process.killProcess(rootPid) }
            exited = runCatching { waitForPidsToExit(listOf(rootPid)) }.getOrDefault(false)
        }
        var descendantsExited = runCatching { waitForPidsToExit(descendants) }.getOrDefault(false)
        if (!descendantsExited) {
            descendants.filter(::isSameUidProcess).forEach { pid ->
                runCatching { android.os.Process.killProcess(pid) }
            }
            descendantsExited = runCatching { waitForPidsToExit(descendants) }.getOrDefault(false)
        }
        check(exited && (child == null || !child.isAlive) && descendantsExited) {
            "Arti or one of its managed child processes could not be stopped"
        }
        if (child != null && process === child) process = null
        processPid = null
        lastKnownManagedPids = emptySet()
        lastDiagnostic = "Arti and managed child processes stopped"
    }

    /**
     * Emergency path used by the five-second UI hold. It intentionally does not
     * acquire the startup monitor: a stalled Arti bootstrap must not block reset.
     */
    fun forceStop() {
        val child = process
        val rootPid = processPid ?: resolveArtiPid()?.also { processPid = it }
        // Arti owns managed PT helpers such as Lyrebird. Retain the last observed
        // descendant list so helpers can still be terminated if Arti exits first.
        val rootIsOurs = rootPid != null && isArtiProcess(rootPid)
        val currentDescendants = if (rootIsOurs && rootPid != null) collectDescendantPids(rootPid) else emptyList()
        val descendants = (lastKnownManagedPids + currentDescendants).toList()
        if (child == null && !rootIsOurs && descendants.isEmpty()) return
        if (descendants.isNotEmpty()) lastKnownManagedPids = descendants.toSet()
        descendants.filter(::isSameUidProcess).forEach { pid ->
            runCatching { android.os.Process.killProcess(pid) }
        }
        val descendantsExited = waitForPidsToExit(descendants)
        var exited = child == null || !child.isAlive
        if (child != null && child.isAlive) {
            child.destroyForcibly()
            exited = runCatching { child.waitFor(3, TimeUnit.SECONDS) }.getOrDefault(false)
            if (!exited || child.isAlive) {
                rootPid?.let { runCatching { android.os.Process.killProcess(it) } }
                exited = runCatching { child.waitFor(2, TimeUnit.SECONDS) }.getOrDefault(false)
            }
        } else if (rootIsOurs && rootPid != null) {
            runCatching { android.os.Process.killProcess(rootPid) }
            exited = runCatching { waitForPidsToExit(listOf(rootPid)) }.getOrDefault(false)
        }
        check(descendantsExited && exited && (child == null || !child.isAlive)) {
            "Arti or one of its managed child processes could not be force-stopped"
        }
        if (child != null && process === child) process = null
        processPid = null
        lastKnownManagedPids = emptySet()
        lastDiagnostic = "Arti and managed child processes force-stopped"
    }

    private fun resolveArtiPid(): Int? {
        val appPid = android.os.Process.myPid()
        val childrenFile = File("/proc/$appPid/task/$appPid/children")
        val childPids = runCatching {
            childrenFile.readText().trim().split(Regex("\\s+")).mapNotNull(String::toIntOrNull)
        }.getOrDefault(emptyList())
        val executable = packagedBinary().absolutePath
        return childPids.firstOrNull { pid ->
            runCatching {
                File("/proc/$pid/cmdline").readBytes().toString(Charsets.UTF_8).contains(executable)
            }.getOrDefault(false)
        }
    }

    private fun snapshotManagedChildren() {
        val rootPid = processPid ?: resolveArtiPid()?.also { processPid = it } ?: return
        if (!isArtiProcess(rootPid)) return
        val observed = runCatching { collectDescendantPids(rootPid) }.getOrNull() ?: return
        if (observed.isNotEmpty()) lastKnownManagedPids = lastKnownManagedPids + observed
    }

    private fun collectDescendantPids(parentPid: Int, visited: MutableSet<Int> = mutableSetOf()): List<Int> {
        if (!visited.add(parentPid)) return emptyList()
        if (!File("/proc/$parentPid").exists()) return emptyList()
        val childrenFile = File("/proc/$parentPid/task/$parentPid/children")
        val childPids = childrenFile.readText().trim().split(Regex("\\s+")).mapNotNull(String::toIntOrNull)
        return childPids.flatMap { collectDescendantPids(it, visited) } + childPids
    }

    private fun isArtiProcess(pid: Int): Boolean {
        if (!isSameUidProcess(pid)) return false
        val executable = packagedBinary().absolutePath
        return runCatching {
            File("/proc/$pid/cmdline").readBytes().toString(Charsets.UTF_8).contains(executable)
        }.getOrDefault(false)
    }

    private fun isSameUidProcess(pid: Int): Boolean {
        val status = runCatching { File("/proc/$pid/status").readLines() }.getOrDefault(emptyList())
        val uidLine = status.firstOrNull { it.startsWith("Uid:") } ?: return false
        return uidLine.trim().split(Regex("\\s+")).getOrNull(1)?.toIntOrNull() == android.os.Process.myUid()
    }

    private fun waitForPidsToExit(pids: List<Int>): Boolean {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
        while (System.nanoTime() < deadline) {
            val stillAlive = pids.any { pid -> File("/proc/$pid").exists() && isSameUidProcess(pid) }
            if (!stillAlive) return true
            try {
                Thread.sleep(50)
            } catch (interrupted: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
        }
        return pids.none { pid -> File("/proc/$pid").exists() && isSameUidProcess(pid) }
    }

    @Synchronized fun wipe() {
        stop()
        val root = File(app.noBackupFilesDir, "arti")
        if (root.exists()) check(root.deleteRecursively()) { "Unable to remove Arti state directory" }
        logFile = null
    }

    fun safeStatus(): String = when { !isBundled() -> "Arti executable missing from APK"; isRunning() -> "Arti process running"; else -> "Arti stopped" }
    private fun packagedBinary() = File(app.applicationInfo.nativeLibraryDir, "libarti.so")
    private fun packagedPluggableTransport() = File(app.applicationInfo.nativeLibraryDir, "liblyrebird.so")

    private fun validateElf(file: File) {
        val header = ByteArray(20)
        file.inputStream().use { check(it.read(header) == header.size) { "Arti ELF header is truncated" } }
        check(header[0] == 0x7f.toByte() && header[1] == 'E'.code.toByte() && header[2] == 'L'.code.toByte() && header[3] == 'F'.code.toByte()) { "Packaged Arti is not an ELF executable" }
        check(header[4] == 2.toByte() && header[5] == 1.toByte()) { "Arti must be ELF64 little-endian" }
        val machine = (header[18].toInt() and 0xff) or ((header[19].toInt() and 0xff) shl 8)
        check(machine == 183) { "Arti ELF machine is $machine; expected AArch64 (183)" }
    }

    private fun readLogTail(): String = runCatching { logFile?.readLines()?.takeLast(35)?.joinToString(" | ")?.take(2500) ?: "No Arti log" }.getOrDefault("Arti log unavailable")

    /** Verifies an actual SOCKS CONNECT through Tor, not merely a listening local port. */
    private fun checkSocksEgress(port: Int, timeoutMs: Long) {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        var lastError: Exception? = null
        val host = "example.com"
        val hostBytes = host.toByteArray(Charsets.US_ASCII)
        while (System.nanoTime() < deadline) {
            snapshotManagedChildren()
            try {
                Socket().use { socket ->
                    socket.connect(InetSocketAddress("127.0.0.1", port), 1_000)
                    socket.soTimeout = 15_000
                    val output = socket.getOutputStream()
                    val input = socket.getInputStream()
                    output.write(byteArrayOf(0x05, 0x01, 0x00)); output.flush()
                    check(input.read() == 0x05 && input.read() == 0x00) { "Arti SOCKS5 authentication negotiation failed" }
                    val request = java.io.ByteArrayOutputStream().apply {
                        write(byteArrayOf(0x05, 0x01, 0x00, 0x03, hostBytes.size.toByte()))
                        write(hostBytes)
                        write(byteArrayOf(0x00, 0x50)) // TCP/80
                    }.toByteArray()
                    output.write(request); output.flush()
                    val version = input.read()
                    val reply = input.read()
                    check(version == 0x05) { "Invalid SOCKS5 CONNECT response version" }
                    check(reply == 0x00) { "Tor SOCKS CONNECT to $host:80 failed with reply=$reply" }
                    check(input.read() == 0) { "Invalid SOCKS5 CONNECT reserved byte" }
                    when (val addressType = input.read()) {
                        0x01 -> repeat(4) { check(input.read() >= 0) { "Truncated IPv4 bind address" } }
                        0x04 -> repeat(16) { check(input.read() >= 0) { "Truncated IPv6 bind address" } }
                        0x03 -> { val length = input.read(); check(length in 0..255); repeat(length) { check(input.read() >= 0) { "Truncated domain bind address" } } }
                        else -> error("Unknown SOCKS5 bind address type: $addressType")
                    }
                    check(input.read() >= 0 && input.read() >= 0) { "Truncated SOCKS5 bind port" }
                }
                return
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                throw e
            } catch (e: Exception) {
                lastError = e
                Thread.sleep(500)
            }
        }
        throw IllegalStateException("Arti SOCKS is listening, but Tor TCP egress verification to $host:80 failed within ${timeoutMs}ms: ${lastError?.message}. ${readLogTail()}", lastError)
    }

    private fun checkSocksReady(port: Int, timeoutMs: Long, error: () -> String) {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        var lastError: Exception? = null
        while (System.nanoTime() < deadline) {
            snapshotManagedChildren()
            val child = process
            if (child != null && !child.isAlive) throw IllegalStateException(error())
            try {
                Socket().use { socket ->
                    socket.connect(InetSocketAddress("127.0.0.1", port), 500)
                    socket.soTimeout = 700
                    socket.getOutputStream().write(byteArrayOf(0x05, 0x01, 0x00)); socket.getOutputStream().flush()
                    val input = socket.getInputStream()
                    require(input.read() == 0x05 && input.read() == 0x00) { "Arti SOCKS5 handshake failed" }
                }
                return
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                throw e
            } catch (e: Exception) { lastError = e; Thread.sleep(250) }
        }
        throw IllegalStateException(error(), lastError)
    }
}
