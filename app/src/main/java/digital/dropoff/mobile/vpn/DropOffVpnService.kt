package digital.dropoff.mobile.vpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.ParcelFileDescriptor
import android.content.pm.ServiceInfo
import digital.dropoff.mobile.MainActivity
import digital.dropoff.mobile.core.LibXrayBridge
import digital.dropoff.mobile.data.SecureStore
import digital.dropoff.mobile.security.PanicWipeCoordinator
import digital.dropoff.mobile.security.LocalProxyCredentials
import digital.dropoff.mobile.tor.ArtiRuntime
import digital.dropoff.mobile.tor.TorSettings
import digital.dropoff.mobile.tor.TorConnectionMode
import digital.dropoff.mobile.tor.TorTransportMode
import digital.dropoff.mobile.data.VpnState
import digital.dropoff.mobile.diagnostics.ConnectivityHealthProbe
import digital.dropoff.mobile.diagnostics.RuntimeLogStore
import digital.dropoff.mobile.routing.AppRoutingMode
import digital.dropoff.mobile.routing.VpnPackagePolicyFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

class DropOffVpnService : VpnService() {
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val engine by lazy { LibXrayBridge() }
    private val arti by lazy { ArtiRuntime(this) }
    private val connectivityProbe by lazy { ConnectivityHealthProbe() }
    private var healthJob: Job? = null
    @Volatile private var activeHealthProbeCredentials: LocalProxyCredentials? = null
    private var tun: ParcelFileDescriptor? = null
    private val stopping = AtomicBoolean(false)
    private val panicWipeRequested = AtomicBoolean(false)
    private val lifecycleGeneration = AtomicLong(0L)
    private val healthGeneration = AtomicLong(0L)
    private val lifecycleMutex = Mutex()
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var currentUnderlyingNetwork: Network? = null
    @Volatile private var networkSummary: String = NetworkSnapshot.LOST.summary()

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_DISCONNECT -> {
                val generation = lifecycleGeneration.incrementAndGet()
                stopTunnel(generation)
            }
            ACTION_FORCE_RESET -> requestForceReset()
            ACTION_PANIC_WIPE -> {
                lifecycleGeneration.incrementAndGet()
                panicWipeRequested.set(true)
                stopping.set(true)
                runCatching { startForegroundCompat() }
                serviceScope.launch { performPanicWipe() }
            }
            ACTION_CONNECT -> {
                val config = intent.getStringExtra(EXTRA_CONFIG)
                if (config.isNullOrBlank()) {
                    VpnStateBus.publish(VpnState(VpnState.Status.DISCONNECTED, "Не удалось начать подключение: отсутствует Xray-конфигурация."))
                    stopSelf(startId)
                } else {
                    try {
                        startForegroundCompat()
                        val dnsBootstrap = intent.getStringExtra(EXTRA_DNS_BOOTSTRAP) ?: DEFAULT_DNS_BOOTSTRAP
                        val routeMode = intent.getStringExtra(EXTRA_APP_ROUTING_MODE) ?: AppRoutingMode.ALL.name
                        val packages = intent.getStringArrayListExtra(EXTRA_APP_PACKAGES).orEmpty()
                        val torEnabled = intent.getBooleanExtra(EXTRA_TOR_ENABLED, false)
                        val torBridges = intent.getStringExtra(EXTRA_TOR_BRIDGES).orEmpty()
                        val torPort = intent.getIntExtra(EXTRA_TOR_PORT, 9150)
                        val torMode = runCatching { TorConnectionMode.valueOf(intent.getStringExtra(EXTRA_TOR_MODE) ?: "TOR_DIRECT") }.getOrDefault(TorConnectionMode.TOR_DIRECT)
                        val torTransport = runCatching {
                            TorTransportMode.valueOf(intent.getStringExtra(EXTRA_TOR_TRANSPORT) ?: if (torBridges.isNotBlank()) "BRIDGE" else "DIRECT")
                        }.getOrDefault(TorTransportMode.DIRECT)
                        val underlayPort = intent.getIntExtra(EXTRA_TOR_UNDERLAY_PORT, TorSettings.DEFAULT_UNDERLAY_SOCKS_PORT)
                        val underlayCredentials = if (torEnabled && torMode == TorConnectionMode.PROXY_TO_TOR) {
                            val username = intent.getStringExtra(EXTRA_TOR_UNDERLAY_USER)
                                ?: error("Missing authenticated local SOCKS username")
                            val password = intent.getStringExtra(EXTRA_TOR_UNDERLAY_PASSWORD)
                                ?: error("Missing authenticated local SOCKS password")
                            LocalProxyCredentials(underlayPort, username, password)
                        } else null
                        val healthProbePort = intent.getIntExtra(EXTRA_HEALTH_PROBE_PORT, 0)
                        val healthProbeUser = intent.getStringExtra(EXTRA_HEALTH_PROBE_USER)
                            ?: error("Missing health probe username")
                        val healthProbePassword = intent.getStringExtra(EXTRA_HEALTH_PROBE_PASSWORD)
                            ?: error("Missing health probe password")
                        val healthProbeCredentials = LocalProxyCredentials(healthProbePort, healthProbeUser, healthProbePassword)
                        // A newer explicit CONNECT supersedes a pending disconnect while it
                        // waits for the lifecycle mutex. The older startup rollback must not stop
                        // the service before this latest request gets its turn.
                        stopping.set(false)
                        val generation = lifecycleGeneration.incrementAndGet()
                        serviceScope.launch { startTunnel(config, dnsBootstrap, routeMode, packages, torEnabled, torBridges, torPort, torMode, torTransport, underlayPort, underlayCredentials, healthProbeCredentials, generation) }
                    } catch (e: Exception) {
                        VpnStateBus.publish(VpnState(VpnState.Status.DISCONNECTED, "Не удалось запустить VPN service: ${e.message}. Runtime не запускался; можно повторить попытку."))
                        stopSelf(startId)
                    }
                }
            }
            else -> stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private suspend fun startTunnel(
        configJson: String,
        dnsBootstrap: String,
        routeMode: String,
        packageNames: List<String>,
        torEnabled: Boolean,
        torBridges: String,
        torPort: Int,
        torMode: TorConnectionMode,
        torTransport: TorTransportMode,
        underlayPort: Int,
        underlayCredentials: LocalProxyCredentials?,
        healthProbeCredentials: LocalProxyCredentials,
        requestGeneration: Long,
    ) = lifecycleMutex.withLock {
        if (requestGeneration != lifecycleGeneration.get() || panicWipeRequested.get()) return@withLock
        if (tun != null) return@withLock
        stopping.set(false)
        activeHealthProbeCredentials = healthProbeCredentials
        VpnStateBus.publish(VpnState(VpnState.Status.STARTING, "Подготовка защищённого туннеля"))
        try {
            val builder = Builder()
                .setSession("DROP//OFF")
                .setMtu(1500)
                .addAddress("10.77.0.1", 30)
                .addAddress("fd00:77:77::1", 126)
                .addRoute("0.0.0.0", 0)
                .addRoute("::", 0)
                // Android sends system DNS packets to this in-TUN address. Xray's DNS
                // outbound hijacks UDP/TCP 53 and forwards them through configured DoH.
                .addDnsServer(digital.dropoff.mobile.core.XrayConfigFactory.TUN_DNS_ADDRESS)
                .setBlocking(true)
            applyPerAppRouting(builder, routeMode, packageNames)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setMetered(false)
            }
            tun = builder.establish() ?: error("Android не выдал TUN-интерфейс")
            startNetworkMonitor()
            check(requestGeneration == lifecycleGeneration.get() && !stopping.get() && !panicWipeRequested.get()) {
                "VPN startup was interrupted before engine start"
            }
            val fd = tun?.fd ?: error("TUN file descriptor недоступен")
            // Start Xray first: Proxy → Tor Arti bootstrap depends on the dedicated
            // loopback SOCKS inbound being live before Arti attempts its first channel.
            // All Tor-routed app traffic remains fail-closed while Arti is starting.
            engine.start(this@DropOffVpnService, fd, JSONObject(configJson), dnsBootstrap)
            check(requestGeneration == lifecycleGeneration.get() && !stopping.get() && !panicWipeRequested.get()) {
                "VPN startup was interrupted after Xray start"
            }
            if (torEnabled) {
                val outboundProxyUri = underlayCredentials?.toSocks5Uri()
                arti.start(
                    TorSettings(enabled = true, mode = torMode, transport = torTransport, bridgesText = torBridges, socksPort = torPort, underlaySocksPort = underlayPort),
                    outboundProxyUri = outboundProxyUri,
                )
            }
            check(requestGeneration == lifecycleGeneration.get() && !stopping.get() && !panicWipeRequested.get()) {
                "VPN startup was interrupted while Arti was starting"
            }
            val connectedDetail = if (torEnabled) {
                "Xray + Arti ${torMode.name} · SOCKS ready · Tor TCP CONNECT check passed (exit IP not independently verified)"
            } else "Xray работает · TUN активен"
            val networkDetail = networkSummary
            VpnStateBus.publish(VpnState(VpnState.Status.CONNECTED, "$connectedDetail · underlay: $networkDetail"))
            updateNotification("Проверка прокси…")
            startHealthMonitor(healthProbeCredentials)
        } catch (e: CancellationException) {
            val cleanupFailures = stopRuntimeComponents("startup cancellation")
            if (cleanupFailures.isNotEmpty()) {
                val detail = "VPN_STOP_FAILED: startup cancellation; ${cleanupFailures.joinToString("; ")}"
                VpnStateBus.publish(VpnState(VpnState.Status.ERROR, detail))
                runCatching { updateNotification("Остановка не завершена · VPN route retained") }
            } else {
                runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
                stopSelf()
            }
            throw e
        } catch (e: Exception) {
            val cleanupFailures = stopRuntimeComponents("startup rollback")
            val panicPending = panicWipeRequested.get()
            val requestSuperseded = requestGeneration != lifecycleGeneration.get()
            val disconnectPending = stopping.get() && !panicPending
            val detail = if (cleanupFailures.isEmpty()) {
                e.message ?: "Не удалось запустить VPN"
            } else {
                "VPN_STOP_FAILED: startup rollback; original=${e.message ?: e.javaClass.simpleName}; " +
                    cleanupFailures.joinToString("; ")
            }
            RuntimeLogStore.append(this@DropOffVpnService, if (cleanupFailures.isEmpty()) "ERROR" else "FATAL", "VpnService", detail)

            if (cleanupFailures.isNotEmpty()) {
                VpnStateBus.publish(VpnState(VpnState.Status.ERROR, detail))
                // Keep the established TUN and foreground service alive. Closing TUN here
                // would restore Android's ordinary network route while cleanup is uncertain.
                updateNotification("Остановка не завершена · VPN route retained")
            } else {
                when {
                    panicPending -> {
                        // performPanicWipe() is queued behind this lifecycle lock and must
                        // remain the owner of the service until it finishes the wipe.
                        VpnStateBus.publish(VpnState(VpnState.Status.STOPPING, "Отключение перед Panic Wipe"))
                    }
                    disconnectPending -> {
                        // Complete the disconnect here before stopSelf can cancel the
                        // queued stopTunnel coroutine waiting for the lifecycle mutex.
                        VpnStateBus.publish(VpnState())
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                    requestSuperseded -> {
                        // A newer CONNECT request owns the foreground service. Leave it
                        // alive so that request can acquire the mutex and start cleanly.
                        VpnStateBus.publish(VpnState(VpnState.Status.STARTING, "Предыдущий запуск отменён · применяем новый запрос"))
                    }
                    else -> {
                        VpnStateBus.publish(VpnState(
                            VpnState.Status.DISCONNECTED,
                            "Не удалось подключиться: $detail. Xray, Arti и TUN очищены; можно повторить запуск.",
                        ))
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                }
            }
        }
    }

    private fun startHealthMonitor(credentials: LocalProxyCredentials) {
        stopHealthMonitor()
        val generation = healthGeneration.incrementAndGet()
        healthJob = serviceScope.launch {
            while (generation == healthGeneration.get() && tun != null && !stopping.get()) {
                val networkAtStart = currentUnderlyingNetwork
                val result = runCatching { connectivityProbe.check(networkAtStart, credentials) }.getOrNull()
                if (generation != healthGeneration.get() || networkAtStart != currentUnderlyingNetwork) break
                val current = VpnStateBus.state.value
                if (current.status == VpnState.Status.CONNECTED && result != null) {
                    val status = when (result.status) {
                        ConnectivityHealthProbe.Status.HEALTHY -> VpnState.ConnectivityStatus.HEALTHY
                        ConnectivityHealthProbe.Status.INTERNET_UNAVAILABLE -> VpnState.ConnectivityStatus.INTERNET_UNAVAILABLE
                        ConnectivityHealthProbe.Status.PROXY_UNREACHABLE -> VpnState.ConnectivityStatus.PROXY_UNREACHABLE
                    }
                    VpnStateBus.publish(current.copy(
                        detail = result.summary,
                        connectivityStatus = status,
                        probeLatencyMs = result.latencyMs,
                    ))
                    updateNotification(result.summary)
                }
                delay(60_000)
            }
        }
    }

    private fun stopHealthMonitor() {
        healthGeneration.incrementAndGet()
        healthJob?.cancel()
        healthJob = null
    }

    /**
     * Track only the Android default network and bind the VPN's underlay to that exact Network.
     * The TUN keeps both IPv4 and IPv6 default routes, so user traffic has no direct route when
     * the underlay disappears. This monitor does not claim that existing TCP/Tor sessions migrate.
     */
    private fun startNetworkMonitor() {
        if (networkCallback != null) return
        val manager = getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                currentUnderlyingNetwork = network
                runCatching { setUnderlyingNetworks(arrayOf(network)) }
                networkSummary = "underlay available · validation pending"
                publishNetworkChange()
            }

            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                // Ignore delayed capability callbacks for a network that is no longer default.
                if (currentUnderlyingNetwork != network) return
                val transport = when {
                    capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> NetworkSnapshot.Transport.WIFI
                    capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> NetworkSnapshot.Transport.CELLULAR
                    capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> NetworkSnapshot.Transport.ETHERNET
                    else -> NetworkSnapshot.Transport.OTHER
                }
                val snapshot = NetworkSnapshot(
                    transport = transport,
                    hasInternet = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET),
                    validated = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
                )
                // Pin the VPN underlay to the callback's Network, not a separately resolved default.
                runCatching { setUnderlyingNetworks(arrayOf(network)) }
                networkSummary = snapshot.summary()
                publishNetworkChange()
            }

            override fun onLost(network: Network) {
                // A stale network's onLost may arrive after a replacement is already available.
                // Clear only if the lost network is still the selected underlay.
                if (currentUnderlyingNetwork == network) {
                    currentUnderlyingNetwork = null
                    runCatching { setUnderlyingNetworks(emptyArray()) }
                    networkSummary = NetworkSnapshot.LOST.summary()
                    publishNetworkChange()
                }
            }
        }
        manager.registerDefaultNetworkCallback(callback)
        networkCallback = callback
    }

    private fun publishNetworkChange() {
        val current = VpnStateBus.state.value
        if (current.status == VpnState.Status.CONNECTED) {
            val detail = current.detail.orEmpty().substringBefore(" · underlay:")
            VpnStateBus.publish(current.copy(
                detail = "$detail · underlay: $networkSummary",
                connectivityStatus = VpnState.ConnectivityStatus.UNKNOWN,
                probeLatencyMs = null,
            ))
            updateNotification("Сеть изменилась · проверка прокси…")
            activeHealthProbeCredentials?.let(::startHealthMonitor)
        }
    }

    private fun stopNetworkMonitor() {
        val callback = networkCallback ?: return
        networkCallback = null
        currentUnderlyingNetwork = null
        runCatching { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(callback) }
        // Restore Android's default-underlay behavior after our VPN lifecycle ends.
        runCatching { setUnderlyingNetworks(null) }
        networkSummary = NetworkSnapshot.LOST.summary()
    }

    private fun applyPerAppRouting(builder: Builder, rawMode: String, packageNames: List<String>) {
        val mode = runCatching { AppRoutingMode.valueOf(rawMode) }.getOrDefault(AppRoutingMode.ALL)
        val policy = VpnPackagePolicyFactory.create(mode, packageNames, packageName)
        policy.allowed.forEach { target ->
            try {
                packageManager.getPackageInfo(target, 0)
                builder.addAllowedApplication(target)
            } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
                // A package can be uninstalled after selection; stale entries are skipped.
            }
        }
        if (mode == AppRoutingMode.ONLY_SELECTED) {
            // At least one selected package must remain installed after filtering.
            require(policy.allowed.any { target -> runCatching { packageManager.getPackageInfo(target, 0) }.isSuccess }) {
                "Ни одно выбранное приложение больше не установлено"
            }
        }
        policy.disallowed.forEach { target ->
            try {
                packageManager.getPackageInfo(target, 0)
                builder.addDisallowedApplication(target)
            } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
                // A stale selected package is harmless; the owner package is always installed.
            }
        }
    }

    /**
     * Stops the engines first and releases TUN only after both stop operations succeed.
     * A failed engine stop leaves the system VPN route established for fail-closed behavior.
     */
    private fun stopRuntimeComponents(reason: String): List<String> {
        stopHealthMonitor()
        activeHealthProbeCredentials = null
        stopNetworkMonitor()

        val failures = RuntimeStopCoordinator.stop(
            stopXray = { engine.stop() },
            stopArti = { arti.stop() },
            closeTun = {
                val activeTun = tun
                if (activeTun != null) {
                    activeTun.close()
                    tun = null
                }
            },
        )
        if (failures.isEmpty()) {
            RuntimeLogStore.append(this, "INFO", "VpnService", "$reason: Xray, Arti and TUN cleanup completed")
        } else {
            failures.forEach { failure ->
                RuntimeLogStore.append(this, "ERROR", "VpnService", "$reason cleanup failed: ${failure.summary()}")
            }
        }
        return failures.map { it.summary() }
    }

    /**
     * Emergency recovery. First kill Arti without waiting for its synchronized startup
     * path, then attempt normal Xray/TUN cleanup. If the lifecycle lock or native Xray
     * shutdown is stuck, terminate this app process: Xray is in-process, so process death
     * is the only available hard stop for the embedded engine.
     */
    private fun requestForceReset() {
        lifecycleGeneration.incrementAndGet()
        stopping.set(true)
        VpnStateBus.publish(VpnState(VpnState.Status.STOPPING, "Аварийный сброс runtime"))
        runCatching { startForegroundCompat() }
        serviceScope.launch {
            val artiTask = serviceScope.async { arti.forceStop() }
            val artiStopped = withTimeoutOrNull(7_500L) {
                runCatching { artiTask.await() }.isSuccess
            } ?: false

            val lockAcquired = withTimeoutOrNull(3_000L) {
                lifecycleMutex.lock()
                true
            } ?: false
            if (!lockAcquired) {
                RuntimeLogStore.append(this@DropOffVpnService, "FATAL", "VpnService", "Emergency reset: lifecycle lock did not release; terminating app process")
                android.os.Process.killProcess(android.os.Process.myPid())
                return@launch
            }

            try {
                stopHealthMonitor()
                activeHealthProbeCredentials = null
                stopNetworkMonitor()
                val xrayTask = serviceScope.async { engine.stop() }
                val xrayStopped = withTimeoutOrNull(3_000L) {
                    runCatching { xrayTask.await() }.isSuccess
                } ?: false
                val artiConfirmed = artiStopped

                val tunClosed = runCatching {
                    tun?.close()
                    tun = null
                }.isSuccess
                if (xrayStopped && artiConfirmed && tunClosed) {
                    VpnStateBus.publish(VpnState(VpnState.Status.DISCONNECTED, "Аварийный сброс завершён: Xray, Arti и TUN остановлены."))
                    RuntimeLogStore.append(this@DropOffVpnService, "WARN", "VpnService", "Emergency runtime reset completed")
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                } else {
                    RuntimeLogStore.append(
                        this@DropOffVpnService,
                        "FATAL",
                        "VpnService",
                        "Emergency reset could not confirm shutdown (xray=$xrayStopped, arti=$artiConfirmed, tun=$tunClosed); terminating app process",
                    )
                    android.os.Process.killProcess(android.os.Process.myPid())
                }
            } finally {
                if (lifecycleMutex.isLocked) lifecycleMutex.unlock()
            }
        }
    }

    private fun stopTunnel(requestGeneration: Long) {
        stopping.set(true)
        VpnStateBus.publish(VpnState(VpnState.Status.STOPPING, "Остановка соединения"))
        RuntimeLogStore.append(this, "INFO", "VpnService", "Disconnect requested")
        serviceScope.launch {
            lifecycleMutex.withLock {
                if (requestGeneration != lifecycleGeneration.get() || panicWipeRequested.get()) return@withLock
                val failures = stopRuntimeComponents("user disconnect")
                if (failures.isEmpty()) {
                    VpnStateBus.publish(VpnState())
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                } else {
                    val detail = "VPN_STOP_FAILED: ${failures.joinToString("; ")}. TUN retained to prevent route bypass; retry disconnect."
                    VpnStateBus.publish(VpnState(VpnState.Status.ERROR, detail))
                    updateNotification("Остановка не завершена · VPN route retained")
                }
            }
        }
    }

    private suspend fun performPanicWipe() = lifecycleMutex.withLock {
        var shutdownComplete = false
        VpnStateBus.publish(VpnState(VpnState.Status.STOPPING, "Emergency wipe in progress"))
        try {
            val stopFailures = stopRuntimeComponents("panic wipe")
            check(stopFailures.isEmpty()) {
                "Не удалось остановить сетевые компоненты: ${stopFailures.joinToString("; ")}"
            }

            arti.wipe()
            PanicWipeCoordinator.wipeLocalState(this, SecureStore(this))
            VpnStateBus.publish(VpnState(VpnState.Status.DISCONNECTED, "PANIC_WIPED"))
            shutdownComplete = true
        } catch (e: Exception) {
            val detail = "Panic wipe incomplete: ${e.message ?: e.javaClass.simpleName}"
            RuntimeLogStore.append(this, "FATAL", "VpnService", detail)
            VpnStateBus.publish(VpnState(VpnState.Status.ERROR, detail))
            updateNotification("Panic wipe incomplete · VPN route retained when available")
        } finally {
            if (shutdownComplete) {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
    }

    override fun onRevoke() {
        val generation = lifecycleGeneration.incrementAndGet()
        stopTunnel(generation)
        super.onRevoke()
    }

    override fun onDestroy() {
        val failures = stopRuntimeComponents("service destroy")
        if (failures.isNotEmpty()) {
            RuntimeLogStore.append(
                this,
                "FATAL",
                "VpnService",
                "Service is being destroyed with unconfirmed runtime cleanup: ${failures.joinToString("; ")}",
            )
        }
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun startForegroundCompat() {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "DROP//OFF VPN", NotificationManager.IMPORTANCE_LOW)
                    .apply { description = "Статус защищённого подключения" },
            )
        }
        val notification = buildNotification("Подготовка соединения")
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun updateNotification(text: String) {
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, buildNotification(text))
    }

    private fun buildNotification(text: String): Notification {
        val openApp = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
                .setSmallIcon(digital.dropoff.mobile.R.drawable.ic_dropoff_launcher)
                .setContentTitle("DROP//OFF")
                .setContentText(text)
                .setContentIntent(openApp)
                .setOngoing(true)
                .setCategory(Notification.CATEGORY_SERVICE)
                .build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
                .setSmallIcon(digital.dropoff.mobile.R.drawable.ic_dropoff_launcher)
                .setContentTitle("DROP//OFF")
                .setContentText(text)
                .setContentIntent(openApp)
                .setOngoing(true)
                .build()
        }
    }

    companion object {
        const val ACTION_CONNECT = "digital.dropoff.mobile.vpn.CONNECT"
        const val ACTION_DISCONNECT = "digital.dropoff.mobile.vpn.DISCONNECT"
        const val ACTION_FORCE_RESET = "digital.dropoff.mobile.vpn.FORCE_RESET"
        const val EXTRA_CONFIG = "xray_config"
        const val EXTRA_DNS_BOOTSTRAP = "dns_bootstrap"
        const val EXTRA_APP_ROUTING_MODE = "app_routing_mode"
        const val EXTRA_APP_PACKAGES = "app_routing_packages"
        const val EXTRA_TOR_ENABLED = "tor_enabled"
        const val EXTRA_TOR_BRIDGES = "tor_bridges"
        const val EXTRA_TOR_PORT = "tor_socks_port"
        const val EXTRA_TOR_MODE = "tor_mode"
        const val EXTRA_TOR_TRANSPORT = "tor_transport"
        const val EXTRA_TOR_UNDERLAY_PORT = "tor_underlay_port"
        const val EXTRA_TOR_UNDERLAY_USER = "tor_underlay_user"
        const val EXTRA_TOR_UNDERLAY_PASSWORD = "tor_underlay_password"
        const val EXTRA_HEALTH_PROBE_PORT = "health_probe_port"
        const val EXTRA_HEALTH_PROBE_USER = "health_probe_user"
        const val EXTRA_HEALTH_PROBE_PASSWORD = "health_probe_password"
        const val ACTION_PANIC_WIPE = "digital.dropoff.mobile.vpn.PANIC_WIPE"
        private const val DEFAULT_DNS_BOOTSTRAP = "1.1.1.1:53"
        private const val CHANNEL_ID = "dropoff-vpn"
        private const val NOTIFICATION_ID = 7301
    }
}
