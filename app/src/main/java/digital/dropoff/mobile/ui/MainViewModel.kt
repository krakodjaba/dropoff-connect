package digital.dropoff.mobile.ui

import android.app.Application
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import androidx.core.content.ContextCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import digital.dropoff.mobile.core.LibXrayBridge
import digital.dropoff.mobile.connection.ConnectionProfile
import digital.dropoff.mobile.connection.ConnectionProfilePolicy
import digital.dropoff.mobile.core.XrayConfigFactory
import digital.dropoff.mobile.data.ProxyNode
import digital.dropoff.mobile.data.SecureStore
import digital.dropoff.mobile.data.SubscriptionException
import digital.dropoff.mobile.data.SubscriptionHttpClient
import digital.dropoff.mobile.data.SubscriptionMetadata
import digital.dropoff.mobile.data.SubscriptionParser
import digital.dropoff.mobile.data.SubscriptionImportPolicy
import digital.dropoff.mobile.data.SubscriptionProvider
import digital.dropoff.mobile.data.SubscriptionGroup
import digital.dropoff.mobile.data.VpnState
import digital.dropoff.mobile.data.toJsonArray
import digital.dropoff.mobile.diagnostics.DiagnosticEvent
import digital.dropoff.mobile.diagnostics.RuntimeLogStore
import digital.dropoff.mobile.diagnostics.XrayMetricsClient
import digital.dropoff.mobile.diagnostics.TrafficRatePolicy
import digital.dropoff.mobile.diagnostics.PingMethod
import digital.dropoff.mobile.diagnostics.ObservatoryMode
import digital.dropoff.mobile.diagnostics.NodeProbeResult
import digital.dropoff.mobile.diagnostics.ObservatorySelectionPolicy
import digital.dropoff.mobile.diagnostics.ObservatoryProbeEngine
import digital.dropoff.mobile.diagnostics.nodeProbeKey
import digital.dropoff.mobile.security.GuardPinPolicy
import digital.dropoff.mobile.security.GuardLockoutPolicy
import digital.dropoff.mobile.security.LocalProxySecurityPolicy
import digital.dropoff.mobile.security.LocalProxyCredentials
import digital.dropoff.mobile.tor.ArtiRuntime
import digital.dropoff.mobile.tor.TorBridgePolicy
import digital.dropoff.mobile.tor.TorTransportMode
import digital.dropoff.mobile.tor.TorSettings
import digital.dropoff.mobile.tor.TorConnectionMode
import digital.dropoff.mobile.privacy.DnsProvider
import digital.dropoff.mobile.privacy.DnsSettings
import digital.dropoff.mobile.privacy.TrackerDomainPolicy
import digital.dropoff.mobile.privacy.dnsSettingsFromJson
import digital.dropoff.mobile.privacy.toJson
import digital.dropoff.mobile.qr.QrCodeTools
import digital.dropoff.mobile.routing.AppRoutingMode
import digital.dropoff.mobile.routing.AppRoutingPolicy
import digital.dropoff.mobile.routing.InstalledApp
import digital.dropoff.mobile.vpn.DropOffVpnService
import digital.dropoff.mobile.vpn.VpnStateBus
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import android.os.SystemClock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.util.UUID


data class MainUiState(
    val nodes: List<ProxyNode> = emptyList(),
    val subscriptionGroups: List<SubscriptionGroup> = emptyList(),
    val selectedGroupId: String? = null,
    val selectedTag: String? = null,
    val metadata: SubscriptionMetadata? = null,
    val subscriptionUrlSet: Boolean = false,
    val subscriptionProvider: SubscriptionProvider = SubscriptionProvider.AUTO,
    val isImporting: Boolean = false,
    val vpn: VpnState = VpnState(),
    val error: String? = null,
    val notice: String? = null,
    val installedApps: List<InstalledApp> = emptyList(),
    val appRoutingMode: AppRoutingMode = AppRoutingMode.ALL,
    val selectedPackages: Set<String> = emptySet(),
    val dnsSettings: DnsSettings = DnsSettings(),
    val trackerProtection: Boolean = false,
    val trackerDomainsText: String = TrackerDomainPolicy.toMultiline(TrackerDomainPolicy.DEFAULT_DOMAINS),
    val chainTags: List<String> = emptyList(),
    val qrExportPayload: String? = null,
    val lastRefreshAt: Long? = null,
    val xrayVersion: String = "Not checked",
    val networkSummary: String = "Checking network…",
    val isTestingLatency: Boolean = false,
    val lastLatencyMs: Long? = null,
    val pingMethod: PingMethod = PingMethod.HTTP_HEAD,
    val observatoryMode: ObservatoryMode = ObservatoryMode.MANUAL,
    val probeResults: Map<String, NodeProbeResult> = emptyMap(),
    val probingNodeKeys: Set<String> = emptySet(),
    val probeProgress: Int = 0,
    val probeTotal: Int = 0,
    val lastProbeAt: Long? = null,
    val lastProbeSummary: String? = null,
    val diagnostics: List<DiagnosticEvent> = emptyList(),
    val appLogText: String = "",
    val artiLogText: String = "",
    val logcatText: String = "",
    val logcatStatus: String = "Logcat не загружен",
    val logsRefreshedAt: Long? = null,
    val isLoadingLogs: Boolean = false,
    val torSettings: TorSettings = TorSettings(),
    val torRuntimeBundled: Boolean = false,
    val torPtHelperBundled: Boolean = false,
    val torRuntimeDiagnostic: String = "Not checked",
    val advancedRoutingText: String = "",
    val connectionProfiles: Map<String, ConnectionProfile> = emptyMap(),
    val sniffingRouteOnly: Boolean = true,
    val guardEnabled: Boolean = false,
    val guardLocked: Boolean = false,
    val trafficUploadBytes: Long = 0L,
    val trafficDownloadBytes: Long = 0L,
    val trafficUploadBytesPerSecond: Long = 0L,
    val trafficDownloadBytesPerSecond: Long = 0L,
)

private data class VpnSessionEndpoints(
    val torSocksPort: Int,
    val underlaySocksPort: Int,
    val metricsCredentials: LocalProxyCredentials,
    val underlayCredentials: LocalProxyCredentials?,
    val healthProbeCredentials: LocalProxyCredentials,
)

class MainViewModel(application: Application) : AndroidViewModel(application) {
    private val secureStore = SecureStore(application)
    private val httpClient = SubscriptionHttpClient(application)
    private val parser = SubscriptionParser()
    private val bridge = LibXrayBridge()
    private val metricsClient = XrayMetricsClient()
    private val observatoryEngine = ObservatoryProbeEngine(bridge)
    private val artiRuntime = ArtiRuntime(application)
    private val mutable = MutableStateFlow(loadInitialState())
    private var guardLockout = loadGuardLockout()
    @Volatile private var panicWipeCompleted = false
    val state = mutable.asStateFlow()

    init {
        viewModelScope.launch {
            VpnStateBus.state.collect { newVpn ->
                if (newVpn.detail == "PANIC_WIPED") {
                    metricsClient.setCredentials(null)
                    panicWipeCompleted = true
                    mutable.value = MainUiState(vpn = newVpn, notice = "Локальные секреты удалены. Импортируй подписку заново.")
                    return@collect
                }
                if (panicWipeCompleted) return@collect
                val previousStatus = mutable.value.vpn.status
                val previousConnectivity = mutable.value.vpn.connectivityStatus
                mutable.value = mutable.value.copy(vpn = newVpn)
                if (newVpn.status == VpnState.Status.DISCONNECTED || newVpn.status == VpnState.Status.ERROR) {
                    metricsClient.setCredentials(null)
                }
                if (previousStatus != newVpn.status) when (newVpn.status) {
                    VpnState.Status.CONNECTED -> recordEvent("VPN connected", "TUN and Xray core report active", "INFO")
                    VpnState.Status.DISCONNECTED -> recordEvent("VPN disconnected", "Tunnel stopped", "INFO")
                    VpnState.Status.ERROR -> recordEvent("VPN error", "Service reported an error", "ERROR")
                    else -> Unit
                }
                if (newVpn.connectivityStatus == VpnState.ConnectivityStatus.PROXY_UNREACHABLE ||
                    newVpn.connectivityStatus == VpnState.ConnectivityStatus.INTERNET_UNAVAILABLE) {
                    if (newVpn.connectivityStatus != previousConnectivity || previousStatus != newVpn.status) {
                        recordEvent("Connectivity degraded", newVpn.detail ?: newVpn.connectivityStatus.name, "ERROR")
                    }
                }
                if (previousConnectivity != VpnState.ConnectivityStatus.HEALTHY &&
                    newVpn.connectivityStatus == VpnState.ConnectivityStatus.HEALTHY) {
                    recordEvent("Connectivity restored", newVpn.detail ?: "Proxy egress is reachable", "INFO")
                }
            }
        }
        loadInstalledApps()
        refreshDiagnostics()
        viewModelScope.launch {
            var previousUpload: Long? = null
            var previousDownload: Long? = null
            var previousAt = 0L
            while (true) {
                if (mutable.value.vpn.isConnected) {
                    val metrics = withContext(Dispatchers.IO) { runCatching { metricsClient.read() }.getOrNull() }
                    if (metrics != null) {
                        val now = SystemClock.elapsedRealtime()
                        val rate = TrafficRatePolicy.calculate(
                            previousUpload, previousDownload, metrics.uploadBytes, metrics.downloadBytes,
                            if (previousAt == 0L) 0L else now - previousAt,
                        )
                        mutable.value = mutable.value.copy(
                            trafficUploadBytes = metrics.uploadBytes,
                            trafficDownloadBytes = metrics.downloadBytes,
                            trafficUploadBytesPerSecond = rate.uploadBytesPerSecond,
                            trafficDownloadBytesPerSecond = rate.downloadBytesPerSecond,
                        )
                        previousUpload = metrics.uploadBytes
                        previousDownload = metrics.downloadBytes
                        previousAt = now
                    } else {
                        mutable.value = mutable.value.copy(
                            trafficUploadBytesPerSecond = 0L,
                            trafficDownloadBytesPerSecond = 0L,
                        )
                        previousUpload = null
                        previousDownload = null
                        previousAt = 0L
                    }
                } else {
                    previousUpload = null
                    previousDownload = null
                    previousAt = 0L
                }
                delay(2000)
            }
        }

    }

    fun importSubscription(url: String, provider: SubscriptionProvider, targetGroupId: String? = null) {
        if (mutable.value.isImporting) return
        mutable.value = mutable.value.copy(isImporting = true, error = null, notice = null)
        viewModelScope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    val response = httpClient.fetch(url, provider)
                    val nodes = parser.parse(response.body)
                    Pair(response, nodes)
                }
                val current = mutable.value
                val currentGroups = current.subscriptionGroups
                val activeGroupBeforeApply = current.selectedGroupId
                val selectedTagBeforeApply = current.selectedTag
                val chainBeforeApply = current.chainTags
                // Migrate old standalone-node storage created by earlier share-link imports
                // into a durable local group before adding a new subscription.
                val migratedLocalGroup = if (currentGroups.isEmpty() && activeGroupBeforeApply == null && current.nodes.isNotEmpty()) {
                    SubscriptionGroup(
                        id = LOCAL_SHARE_LINKS_GROUP,
                        name = "Локальные подключения",
                        url = "local://share-links",
                        metadata = SubscriptionMetadata(),
                        nodes = current.nodes,
                        updatedAt = System.currentTimeMillis(),
                    )
                } else null
                val baseGroups = if (migratedLocalGroup != null) listOf(migratedLocalGroup) else currentGroups
                val existing = baseGroups.firstOrNull { it.id == targetGroupId } ?: baseGroups.firstOrNull { it.url == url }
                val group = SubscriptionGroup(
                    id = existing?.id ?: UUID.randomUUID().toString(),
                    name = existing?.name ?: result.first.metadata.title ?: runCatching { URI(url).host }.getOrNull()?.take(80) ?: "Subscription",
                    url = url,
                    metadata = result.first.metadata,
                    nodes = result.second.filterNot { it.tag in existing?.excludedNodeTags.orEmpty() },
                    updatedAt = System.currentTimeMillis(),
                    excludedNodeTags = existing?.excludedNodeTags.orEmpty(),
                )
                val groups = (baseGroups.filterNot { it.id == group.id } + group).sortedBy { it.name.lowercase() }
                persistSubscriptionGroups(groups)
                val activateUpdatedGroup = activeGroupBeforeApply == null || activeGroupBeforeApply == group.id
                val activeGroupId = if (activateUpdatedGroup) group.id else activeGroupBeforeApply
                val activeGroup = groups.firstOrNull { it.id == activeGroupId }
                if (activateUpdatedGroup) {
                    persistSuccessfulImport(url, provider, result.first.metadata, result.second)
                    secureStore.putString(KEY_SELECTED_GROUP, group.id)
                }
                // A successful fresh import starts a new local session after Panic Wipe.
                panicWipeCompleted = false
                mutable.value = mutable.value.copy(
                    subscriptionGroups = groups,
                    selectedGroupId = activeGroup?.id,
                    nodes = activeGroup?.nodes.orEmpty(),
                    selectedTag = if (activateUpdatedGroup) activeGroup?.nodes?.firstOrNull { it.tag == selectedTagBeforeApply }?.tag ?: activeGroup?.nodes?.firstOrNull()?.tag else selectedTagBeforeApply,
                    chainTags = if (activateUpdatedGroup) emptyList() else chainBeforeApply,
                    metadata = activeGroup?.takeUnless { it.url.startsWith("local://") }?.metadata,
                    subscriptionUrlSet = activeGroup?.url?.startsWith("https://", ignoreCase = true) == true,
                    subscriptionProvider = if (activateUpdatedGroup) provider else mutable.value.subscriptionProvider,
                    isImporting = false,
                    notice = if (existing == null) "Добавлен профиль «${group.name}» · ${group.nodes.size} узлов" else "Профиль «${group.name}» обновлён · ${group.nodes.size} узлов",
                    error = null,
                    lastRefreshAt = activeGroup?.updatedAt,
                )
                recordEvent("Subscription imported", "${result.second.size} node(s) · ${provider.name}")
            } catch (e: SubscriptionException) {
                mutable.value = mutable.value.copy(isImporting = false, error = e.message ?: "Ошибка подписки")
                recordEvent("Subscription import failed", e.category.name, "ERROR")
            } catch (e: Exception) {
                mutable.value = mutable.value.copy(isImporting = false, error = e.message ?: "Не удалось разобрать подписку")
                recordEvent("Subscription import failed", e.javaClass.simpleName, "ERROR")
            }
        }
    }

    fun refreshSubscription() {
        val selectedGroup = mutable.value.subscriptionGroups.firstOrNull { it.id == mutable.value.selectedGroupId }
        if (selectedGroup?.url?.startsWith("local://") == true) {
            mutable.value = mutable.value.copy(error = "Локальный профиль не является HTTPS-подпиской")
            return
        }
        if (selectedGroup != null) refreshSubscriptionGroup(selectedGroup.id)
        else {
            val url = secureStore.getString(KEY_SUBSCRIPTION_URL)
            if (url.isNullOrBlank()) mutable.value = mutable.value.copy(error = "Сохранённая subscription URL отсутствует")
            else importSubscription(url, SubscriptionProvider.AUTO)
        }
    }

    fun refreshSubscriptionGroup(groupId: String) {
        val group = mutable.value.subscriptionGroups.firstOrNull { it.id == groupId } ?: return
        if (group.url.startsWith("local://")) return
        importSubscription(group.url, SubscriptionProvider.AUTO, group.id)
    }

    fun selectSubscriptionGroup(groupId: String) {
        val group = mutable.value.subscriptionGroups.firstOrNull { it.id == groupId } ?: return
        mutable.value = mutable.value.copy(
            selectedGroupId = group.id, nodes = group.nodes, metadata = group.metadata.takeUnless { group.url.startsWith("local://") },
            selectedTag = group.nodes.firstOrNull()?.tag, chainTags = emptyList(),
            subscriptionUrlSet = group.url.startsWith("https://", ignoreCase = true), lastRefreshAt = group.updatedAt,
        )
        secureStore.putString(KEY_SELECTED_GROUP, group.id)
        group.nodes.firstOrNull()?.tag?.let { secureStore.putString(KEY_SELECTED_TAG, it) }
        secureStore.putString(KEY_NODES, group.nodes.toJsonArray().toString())
        secureStore.putString(KEY_CHAIN_TAGS, "[]")
        if (group.url.startsWith("local://")) {
            secureStore.remove(KEY_SUBSCRIPTION_URL)
            secureStore.remove(KEY_PROVIDER)
            secureStore.remove(KEY_METADATA)
        } else {
            secureStore.putString(KEY_METADATA, group.metadata.toJson().toString())
            secureStore.putString(KEY_SUBSCRIPTION_URL, group.url)
        }
    }

    fun deleteSubscriptionGroup(groupId: String) {
        val groups = mutable.value.subscriptionGroups.filterNot { it.id == groupId }
        persistSubscriptionGroups(groups)
        val next = groups.firstOrNull()
        mutable.value = mutable.value.copy(subscriptionGroups = groups, selectedGroupId = next?.id,
            nodes = next?.nodes.orEmpty(), metadata = next?.takeUnless { it.url.startsWith("local://") }?.metadata, selectedTag = next?.nodes?.firstOrNull()?.tag,
            subscriptionUrlSet = next?.url?.startsWith("https://", ignoreCase = true) == true, chainTags = emptyList(), notice = "Группа удалена")
        if (next != null) selectSubscriptionGroup(next.id) else {
            listOf(KEY_SUBSCRIPTION_URL, KEY_PROVIDER, KEY_NODES, KEY_METADATA, KEY_SELECTED_TAG, KEY_SELECTED_GROUP, KEY_CHAIN_TAGS).forEach(secureStore::remove)
        }
        recordEvent("Subscription group deleted", "Group and its local nodes removed")
    }

    fun deleteNode(tag: String) {
        val current = mutable.value
        val groupId = current.selectedGroupId
        if (groupId == null) {
            val nodes = current.nodes.filterNot { it.tag == tag }
            secureStore.putString(KEY_NODES, nodes.toJsonArray().toString())
            mutable.value = current.copy(nodes = nodes, selectedTag = nodes.firstOrNull()?.tag,
                chainTags = current.chainTags.filterNot { it == tag }, notice = "Узел удалён")
        } else {
            val groups = current.subscriptionGroups.map { group ->
                if (group.id == groupId) group.copy(nodes = group.nodes.filterNot { it.tag == tag }, excludedNodeTags = if (group.url.startsWith("local://")) group.excludedNodeTags else group.excludedNodeTags + tag) else group
            }
            persistSubscriptionGroups(groups)
            val active = groups.firstOrNull { it.id == groupId } ?: groups.firstOrNull()
            mutable.value = current.copy(subscriptionGroups = groups, selectedGroupId = active?.id,
                nodes = active?.nodes.orEmpty(), selectedTag = active?.nodes?.firstOrNull()?.tag,
                chainTags = current.chainTags.filterNot { it == tag }, notice = "Узел удалён")
            if (active != null) selectSubscriptionGroup(active.id) else {
                listOf(KEY_SUBSCRIPTION_URL, KEY_PROVIDER, KEY_NODES, KEY_METADATA, KEY_SELECTED_TAG, KEY_SELECTED_GROUP, KEY_CHAIN_TAGS).forEach(secureStore::remove)
            }
        }
        recordEvent("Node deleted", "One node removed from its local group")
    }

    fun restoreDeletedNodes(groupId: String) {
        val group = mutable.value.subscriptionGroups.firstOrNull { it.id == groupId } ?: return
        if (group.url.startsWith("local://") || group.excludedNodeTags.isEmpty()) return
        val groups = mutable.value.subscriptionGroups.map { if (it.id == groupId) it.copy(excludedNodeTags = emptySet()) else it }
        persistSubscriptionGroups(groups)
        mutable.value = mutable.value.copy(subscriptionGroups = groups, notice = "Локальные исключения сброшены; обнови группу для восстановления узлов")
        refreshSubscriptionGroup(groupId)
    }

    fun copySubscriptionUrl(groupId: String) {
        val group = mutable.value.subscriptionGroups.firstOrNull { it.id == groupId } ?: return
        val clipboard = getApplication<Application>().getSystemService(android.content.ClipboardManager::class.java)
        clipboard.setPrimaryClip(android.content.ClipData.newPlainText("DROP//OFF subscription", group.url))
        mutable.value = mutable.value.copy(notice = "Ссылка подписки скопирована")
    }

    fun shareSubscriptionQr(groupId: String) {
        val group = mutable.value.subscriptionGroups.firstOrNull { it.id == groupId } ?: return
        if (group.url.toByteArray(Charsets.UTF_8).size > QrCodeTools.MAX_QR_PAYLOAD_BYTES) {
            mutable.value = mutable.value.copy(error = "URL слишком длинный для QR-кода; используй копирование или Share")
            return
        }
        mutable.value = mutable.value.copy(qrExportPayload = group.url, error = null)
    }

    fun shareSubscriptionLink(groupId: String) {
        val group = mutable.value.subscriptionGroups.firstOrNull { it.id == groupId } ?: return
        val intent = Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, group.url); addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
        runCatching { getApplication<Application>().startActivity(Intent.createChooser(intent, "Share subscription").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            .onFailure { mutable.value = mutable.value.copy(error = "Не удалось открыть share sheet: ${it.message}") }
    }

    fun changeSubscriptionUrl(groupId: String, newUrl: String) {
        val old = mutable.value.subscriptionGroups.firstOrNull { it.id == groupId } ?: return
        if (newUrl.trim() == old.url) return
        importSubscription(newUrl.trim(), SubscriptionProvider.AUTO, groupId)
    }

    fun importShareLinks(text: String) {
        if (mutable.value.isImporting) return
        mutable.value = mutable.value.copy(isImporting = true, error = null, notice = null)
        viewModelScope.launch {
            try {
                val incoming = withContext(Dispatchers.IO) { parser.parse(text) }
                val current = mutable.value
                val existingLocal = current.subscriptionGroups.firstOrNull { it.id == LOCAL_SHARE_LINKS_GROUP }
                val baseLocalNodes = existingLocal?.nodes ?: if (current.selectedGroupId == null) current.nodes else emptyList()
                val mergedNodes = SubscriptionImportPolicy.mergeLocalNodes(baseLocalNodes, incoming)
                val updatedAt = System.currentTimeMillis()
                val localGroup = SubscriptionGroup(
                    id = LOCAL_SHARE_LINKS_GROUP,
                    name = existingLocal?.name ?: "Локальные подключения",
                    url = "local://share-links",
                    metadata = SubscriptionMetadata(),
                    nodes = mergedNodes,
                    updatedAt = updatedAt,
                    excludedNodeTags = existingLocal?.excludedNodeTags.orEmpty(),
                )
                val groups = (current.subscriptionGroups.filterNot { it.id == LOCAL_SHARE_LINKS_GROUP } + localGroup)
                    .sortedBy { it.name.lowercase() }
                persistSubscriptionGroups(groups)

                // Adding share links must never delete subscription profiles. Keep the
                // current profile selected; activate the local group only when no profile
                // was selected before this import or the local group was already active.
                val activateLocalGroup = current.selectedGroupId == null || current.selectedGroupId == LOCAL_SHARE_LINKS_GROUP
                val activeGroupId = if (activateLocalGroup) LOCAL_SHARE_LINKS_GROUP else current.selectedGroupId
                val activeGroup = groups.firstOrNull { it.id == activeGroupId }
                if (activateLocalGroup) {
                    secureStore.putString(KEY_SELECTED_GROUP, LOCAL_SHARE_LINKS_GROUP)
                    secureStore.putString(KEY_NODES, localGroup.nodes.toJsonArray().toString())
                    secureStore.remove(KEY_SUBSCRIPTION_URL)
                    secureStore.remove(KEY_PROVIDER)
                    secureStore.remove(KEY_METADATA)
                    secureStore.putString(KEY_SELECTED_TAG,
                        localGroup.nodes.firstOrNull { it.tag == current.selectedTag }?.tag ?: localGroup.nodes.first().tag)
                    secureStore.putString(KEY_CHAIN_TAGS, "[]")
                    secureStore.putString(KEY_LAST_REFRESH_AT, updatedAt.toString())
                }

                panicWipeCompleted = false
                val addedCount = mergedNodes.size - baseLocalNodes.size
                mutable.value = current.copy(
                    subscriptionGroups = groups,
                    selectedGroupId = activeGroup?.id,
                    nodes = activeGroup?.nodes ?: current.nodes,
                    selectedTag = if (activateLocalGroup) {
                        localGroup.nodes.firstOrNull { it.tag == current.selectedTag }?.tag ?: localGroup.nodes.firstOrNull()?.tag
                    } else current.selectedTag,
                    chainTags = if (activateLocalGroup) emptyList() else current.chainTags,
                    metadata = if (activeGroup?.url?.startsWith("local://") == true) null else activeGroup?.metadata ?: current.metadata,
                    subscriptionUrlSet = activeGroup?.url?.startsWith("https://", ignoreCase = true) == true,
                    subscriptionProvider = if (activateLocalGroup) SubscriptionProvider.AUTO else current.subscriptionProvider,
                    isImporting = false,
                    notice = if (addedCount > 0) "Добавлено локальных узлов: $addedCount · всего ${localGroup.nodes.size}" else "Эти узлы уже есть в локальном профиле · всего ${localGroup.nodes.size}",
                    error = null,
                    lastRefreshAt = if (activateLocalGroup) updatedAt else current.lastRefreshAt,
                )
                recordEvent("Share links imported", "$addedCount new node(s) · ${incoming.size} parsed")
            } catch (e: Exception) {
                mutable.value = mutable.value.copy(isImporting = false, error = e.message ?: "Не удалось разобрать ссылки")
                recordEvent("Share-link import failed", e.javaClass.simpleName, "ERROR")
            }
        }
    }

    fun importQrImage(uri: Uri) {
        if (mutable.value.isImporting) return
        mutable.value = mutable.value.copy(isImporting = true, error = null, notice = null)
        viewModelScope.launch {
            try {
                val payload = withContext(Dispatchers.IO) { QrCodeTools.decodeImage(getApplication(), uri) }
                mutable.value = mutable.value.copy(isImporting = false)
                recordEvent("QR decoded", "Payload length: ${payload.length} characters")
                if (payload.trimStart().startsWith("https://", true)) {
                    importSubscription(payload.trim(), SubscriptionProvider.AUTO)
                } else {
                    importShareLinks(payload)
                }
            } catch (e: Exception) {
                mutable.value = mutable.value.copy(isImporting = false, error = e.message ?: "Не удалось импортировать QR")
                recordEvent("QR import failed", e.javaClass.simpleName, "ERROR")
            }
        }
    }

    fun selectNode(tag: String) {
        if (mutable.value.nodes.none { it.tag == tag }) return
        mutable.value = mutable.value.copy(selectedTag = tag, chainTags = emptyList(), notice = null)
        secureStore.putString(KEY_SELECTED_TAG, tag)
        secureStore.putString(KEY_CHAIN_TAGS, "[]")
        recordEvent("Node selected", "Selected node changed")
    }

    fun setAppRoutingMode(mode: AppRoutingMode) {
        mutable.value = mutable.value.copy(appRoutingMode = mode, notice = "Правила per-app применятся после переподключения")
        secureStore.putString(KEY_APP_ROUTING_MODE, mode.name)
        recordEvent("App routing changed", mode.name)
    }

    fun togglePackage(packageName: String) {
        val selected = mutable.value.selectedPackages.toMutableSet()
        if (!selected.add(packageName)) selected.remove(packageName)
        if (selected.size > AppRoutingPolicy.MAX_PACKAGES) {
            mutable.value = mutable.value.copy(error = "Можно выбрать не более ${AppRoutingPolicy.MAX_PACKAGES} приложений")
            return
        }
        mutable.value = mutable.value.copy(
            selectedPackages = selected,
            notice = "Правила per-app применятся после переподключения",
        )
        persistPackages(selected)
    }

    fun setDnsProvider(provider: DnsProvider) {
        val updated = mutable.value.dnsSettings.copy(provider = provider)
        mutable.value = mutable.value.copy(dnsSettings = updated, notice = "DNS-настройки применятся после переподключения")
        persistDns(updated)
        recordEvent("DNS provider changed", provider.name)
    }

    fun setCustomDohUrl(url: String) {
        val updated = mutable.value.dnsSettings.copy(provider = DnsProvider.CUSTOM, customDohUrl = url)
        mutable.value = mutable.value.copy(dnsSettings = updated)
        persistDns(updated)
    }

    fun setTrackerProtection(enabled: Boolean) {
        mutable.value = mutable.value.copy(trackerProtection = enabled, notice = "Tracker protection применится после переподключения")
        secureStore.putString(KEY_TRACKER_ENABLED, enabled.toString())
        recordEvent("Tracker protection changed", if (enabled) "Enabled" else "Disabled")
    }

    fun setTrackerDomains(raw: String) {
        mutable.value = mutable.value.copy(trackerDomainsText = raw)
        secureStore.putString(KEY_TRACKER_DOMAINS, raw)
    }

    fun setTorEnabled(enabled: Boolean) {
        if (enabled && !artiRuntime.isBundled()) {
            mutable.value = mutable.value.copy(error = "Arti runtime отсутствует в APK. Сначала собери native/arti и добавь libarti.so в jniLibs/arm64-v8a.")
            return
        }
        val updated = mutable.value.torSettings.copy(enabled = enabled, mode = if (enabled && mutable.value.torSettings.mode == TorConnectionMode.DISABLED) TorConnectionMode.TOR_DIRECT else if (!enabled) TorConnectionMode.DISABLED else mutable.value.torSettings.mode)
        mutable.value = mutable.value.copy(torSettings = updated, notice = "Tor egress применится после переподключения")
        persistTorSettings(updated)
        recordEvent("Tor egress changed", if (enabled) "Enabled" else "Disabled")
    }


    fun setTorMode(mode: TorConnectionMode) {
        if (mode != TorConnectionMode.DISABLED && !artiRuntime.isBundled()) {
            mutable.value = mutable.value.copy(error = "Arti executable отсутствует в APK или не извлекается Android")
            return
        }
        val updated = mutable.value.torSettings.copy(enabled = mode != TorConnectionMode.DISABLED, mode = mode)
        mutable.value = mutable.value.copy(torSettings = updated, notice = "Режим Tor применится после переподключения")
        persistTorSettings(updated)
        recordEvent("Tor connection mode changed", mode.name)
    }

    fun setTorTransport(transport: TorTransportMode) {
        if (transport.requiresHelper && !artiRuntime.isPluggableTransportBundled()) {
            mutable.value = mutable.value.copy(error = "Lyrebird ARM64 helper отсутствует в APK. Собери его через .\\scripts\\build-pt-android.ps1 и повтори установку.")
            return
        }
        val current = mutable.value.torSettings
        // Bridge syntax is transport-specific; never carry an obfs4 line into
        // Snowflake/WebTunnel or a vanilla line into a PT mode.
        val bridges = if (current.transport == transport) current.bridgesText else ""
        val updated = current.copy(transport = transport, bridgesText = bridges)
        mutable.value = mutable.value.copy(torSettings = updated, error = null, notice = "Tor transport применится после переподключения")
        persistTorSettings(updated)
        recordEvent("Tor transport changed", transport.name)
    }

    fun setTorBridges(raw: String) {
        try {
            TorBridgePolicy.normalize(raw, mutable.value.torSettings.transport)
            val updated = mutable.value.torSettings.copy(bridgesText = raw)
            mutable.value = mutable.value.copy(torSettings = updated, error = null)
            persistTorSettings(updated)
        } catch (e: Exception) {
            mutable.value = mutable.value.copy(torSettings = mutable.value.torSettings.copy(bridgesText = raw), error = e.message)
        }
    }

    fun setSniffingRouteOnly(enabled: Boolean) {
        secureStore.putString(KEY_SNIFFING_ROUTE_ONLY, enabled.toString())
        mutable.value = mutable.value.copy(sniffingRouteOnly = enabled, notice = "Route-only setting saved. Applies after reconnect.")
        recordEvent("Xray route-only changed", enabled.toString())
    }
    fun setConnectionProfile(profile: ConnectionProfile, nodeTag: String? = null) {
        val current = mutable.value
        val targetTag = nodeTag ?: current.selectedTag
        val node = current.nodes.firstOrNull { it.tag == targetTag }
        if (node == null) { mutable.value = current.copy(error = "Сначала выбери узел для настройки соединения"); return }
        try {
            ConnectionProfilePolicy.apply(node.outboundJson, profile)
            val updated = current.connectionProfiles.toMutableMap().apply { put(ConnectionProfilePolicy.key(node), profile) }
            secureStore.putString(KEY_CONNECTION_PROFILES, JSONObject().apply { updated.forEach { (key, value) -> put(key, value.toJson()) } }.toString())
            mutable.value = current.copy(connectionProfiles = updated, notice = "Параметры соединения сохранены для ${node.tag}. Применятся при следующем подключении.", error = null)
            recordEvent("Connection profile updated", "Per-node transport profile saved")
        } catch (error: Exception) { mutable.value = current.copy(error = error.message ?: "Некорректный профиль соединения") }
    }
    fun setAdvancedRoutingText(raw: String) {
        mutable.value = mutable.value.copy(advancedRoutingText = raw)
        secureStore.putString(KEY_ADVANCED_ROUTING, raw)
    }

    fun setGuardPin(pin: String) {
        try {
            val verifier = GuardPinPolicy.create(pin)
            secureStore.putString(KEY_GUARD_PIN_SALT, verifier.salt)
            secureStore.putString(KEY_GUARD_PIN_HASH, verifier.hash)
            secureStore.putString(KEY_GUARD_ENABLED, "true")
            resetGuardLockout()
            mutable.value = mutable.value.copy(guardEnabled = true, guardLocked = false, notice = "DROP//OFF Guard включён")
            recordEvent("Guard enabled", "Encrypted PIN verifier stored in Android Keystore-backed storage")
        } catch (e: Exception) {
            mutable.value = mutable.value.copy(error = e.message ?: "Не удалось включить Guard")
        }
    }

    fun unlockGuard(pin: String) {
        if (!mutable.value.guardEnabled) return
        val now = System.currentTimeMillis()
        guardLockout = loadGuardLockout()
        if (GuardLockoutPolicy.isBlocked(guardLockout, now)) {
            mutable.value = mutable.value.copy(error = "Guard временно заблокирован после неверных PIN")
            return
        }
        val salt = secureStore.getString(KEY_GUARD_PIN_SALT)
        val hash = secureStore.getString(KEY_GUARD_PIN_HASH)
        val accepted = salt != null && hash != null && GuardPinPolicy.verify(pin, GuardPinPolicy.Verifier(salt, hash))
        if (accepted) {
            resetGuardLockout()
            mutable.value = mutable.value.copy(guardLocked = false, error = null)
            recordEvent("Guard unlocked", "PIN verified")
        } else {
            guardLockout = GuardLockoutPolicy.recordFailure(guardLockout, now)
            persistGuardLockout(guardLockout)
            mutable.value = mutable.value.copy(error = "Неверный PIN")
        }
    }

    fun lockGuard() {
        if (mutable.value.guardEnabled) mutable.value = mutable.value.copy(guardLocked = true)
    }

    fun disableGuard() {
        secureStore.remove(KEY_GUARD_PIN_SALT)
        secureStore.remove(KEY_GUARD_PIN_HASH)
        secureStore.remove(KEY_GUARD_ENABLED)
        resetGuardLockout()
        mutable.value = mutable.value.copy(guardEnabled = false, guardLocked = false, notice = "Guard отключён")
        recordEvent("Guard disabled", "PIN verifier removed")
    }

    fun panicWipe() {
        try {
            val intent = Intent(getApplication<Application>(), DropOffVpnService::class.java).apply {
                action = DropOffVpnService.ACTION_PANIC_WIPE
            }
            ContextCompat.startForegroundService(getApplication(), intent)
            mutable.value = MainUiState(error = null, notice = "Аварийная очистка запрошена; проверь статус службы")
        } catch (e: Exception) {
            mutable.value = mutable.value.copy(error = "Не удалось запустить Panic Wipe: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    fun addNodeToChain(tag: String) {
        val current = mutable.value
        if (current.nodes.none { it.tag == tag }) return
        val chain = current.chainTags.toMutableList()
        if (tag in chain) return
        if (chain.size >= XrayConfigFactory.MAX_CHAIN_HOPS) {
            mutable.value = current.copy(error = "Цепочка ограничена ${XrayConfigFactory.MAX_CHAIN_HOPS} узлами")
            return
        }
        chain += tag
        updateChain(chain)
    }

    fun removeChainNode(tag: String) = updateChain(mutable.value.chainTags.filterNot { it == tag })

    fun moveChainNode(index: Int, delta: Int) {
        val chain = mutable.value.chainTags.toMutableList()
        val target = index + delta
        if (index !in chain.indices || target !in chain.indices) return
        val value = chain.removeAt(index)
        chain.add(target, value)
        updateChain(chain)
    }

    fun clearChain() = updateChain(emptyList())

    private fun updateChain(chain: List<String>) {
        mutable.value = mutable.value.copy(
            chainTags = chain,
            selectedTag = chain.lastOrNull() ?: mutable.value.selectedTag,
            notice = if (chain.size > 1) "Цепочка: ${chain.size} hops · применится после переподключения" else "Цепочка обновлена",
        )
        secureStore.putString(KEY_CHAIN_TAGS, JSONArray(chain).toString())
        chain.lastOrNull()?.let { secureStore.putString(KEY_SELECTED_TAG, it) }
        recordEvent("Proxy chain changed", if (chain.isEmpty()) "Single node mode" else "${chain.size} hop(s)")
    }

    fun startVpn() {
        val current = mutable.value
        if (current.nodes.isEmpty()) {
            mutable.value = current.copy(error = "Сначала импортируйте подписку или ссылку узла")
            return
        }
        val sessionSecurity = try {
            val torPort = if (current.torSettings.enabled) {
                LocalProxySecurityPolicy.allocateLoopbackPort()
            } else current.torSettings.socksPort
            val underlayCredentials = if (current.torSettings.enabled && current.torSettings.mode == TorConnectionMode.PROXY_TO_TOR) {
                LocalProxySecurityPolicy.createSession(setOf(torPort))
            } else null
            val underlayPort = if (current.torSettings.enabled) {
                underlayCredentials?.port ?: LocalProxySecurityPolicy.allocateLoopbackPort(setOf(torPort))
            } else current.torSettings.underlaySocksPort
            val metricsCredentials = LocalProxySecurityPolicy.createSession(
                setOf(torPort, underlayPort).filter { it in 1024..65535 }.toSet(),
            )
            val healthCredentials = LocalProxySecurityPolicy.createSession(
                setOf(torPort, underlayPort, metricsCredentials.port),
            )
            VpnSessionEndpoints(torPort, underlayPort, metricsCredentials, underlayCredentials, healthCredentials)
        } catch (e: Exception) {
            mutable.value = current.copy(error = "Не удалось подготовить локальные endpoint’ы VPN: ${e.message}")
            return
        }
        val torRuntimePort = sessionSecurity.torSocksPort
        val underlayPort = sessionSecurity.underlaySocksPort
        val underlayCredentials = sessionSecurity.underlayCredentials
        val config = try {
            AppRoutingPolicy.validate(current.appRoutingMode, current.selectedPackages)
            val trackerDomains = if (current.trackerProtection) {
                TrackerDomainPolicy.normalize(current.trackerDomainsText)
            } else {
                emptyList()
            }
            XrayConfigFactory.create(
                nodes = current.nodes,
                selectedTag = current.chainTags.lastOrNull() ?: current.selectedTag ?: current.nodes.first().tag,
                chainTags = current.chainTags,
                dnsSettings = current.dnsSettings,
                trackerProtection = current.trackerProtection,
                trackerDomains = trackerDomains,
                torEnabled = current.torSettings.enabled,
                torSocksPort = torRuntimePort,
                advancedRoutingText = current.advancedRoutingText,
                connectionProfiles = current.connectionProfiles,
                sniffingRouteOnly = current.sniffingRouteOnly,
                torMode = current.torSettings.mode,
                torUnderlayPort = underlayPort,
                torUnderlayCredentials = underlayCredentials,
                metricsPort = sessionSecurity.metricsCredentials.port,
                metricsCredentials = sessionSecurity.metricsCredentials,
                healthProbeCredentials = sessionSecurity.healthProbeCredentials,
            ).toString()
        } catch (e: Exception) {
            mutable.value = current.copy(error = e.message ?: "Не удалось сформировать Xray-конфигурацию")
            return
        }
        val intent = Intent(getApplication(), DropOffVpnService::class.java).apply {
            action = DropOffVpnService.ACTION_CONNECT
            putExtra(DropOffVpnService.EXTRA_CONFIG, config)
            putExtra(DropOffVpnService.EXTRA_DNS_BOOTSTRAP, current.dnsSettings.bootstrapResolver)
            putExtra(DropOffVpnService.EXTRA_APP_ROUTING_MODE, current.appRoutingMode.name)
            putStringArrayListExtra(DropOffVpnService.EXTRA_APP_PACKAGES, ArrayList(current.selectedPackages))
            putExtra(DropOffVpnService.EXTRA_TOR_ENABLED, current.torSettings.enabled)
            putExtra(DropOffVpnService.EXTRA_TOR_BRIDGES, current.torSettings.bridgesText)
            putExtra(DropOffVpnService.EXTRA_TOR_PORT, torRuntimePort)
            putExtra(DropOffVpnService.EXTRA_TOR_MODE, current.torSettings.mode.name)
            putExtra(DropOffVpnService.EXTRA_TOR_TRANSPORT, current.torSettings.transport.name)
            putExtra(DropOffVpnService.EXTRA_TOR_UNDERLAY_PORT, underlayPort)
            underlayCredentials?.let { credentials ->
                putExtra(DropOffVpnService.EXTRA_TOR_UNDERLAY_USER, credentials.username)
                putExtra(DropOffVpnService.EXTRA_TOR_UNDERLAY_PASSWORD, credentials.password)
            }
            putExtra(DropOffVpnService.EXTRA_HEALTH_PROBE_PORT, sessionSecurity.healthProbeCredentials.port)
            putExtra(DropOffVpnService.EXTRA_HEALTH_PROBE_USER, sessionSecurity.healthProbeCredentials.username)
            putExtra(DropOffVpnService.EXTRA_HEALTH_PROBE_PASSWORD, sessionSecurity.healthProbeCredentials.password)
        }
        try {
            metricsClient.setCredentials(sessionSecurity.metricsCredentials)
            ContextCompat.startForegroundService(getApplication(), intent)
            recordEvent("VPN start requested", "${current.appRoutingMode.name} · DNS ${current.dnsSettings.provider.name}")
        } catch (e: Exception) {
            metricsClient.setCredentials(null)
            mutable.value = current.copy(error = "Не удалось запустить VPN Service: ${e.message}")
            recordEvent("VPN start request failed", e.javaClass.simpleName, "ERROR")
        }
    }

    fun stopVpn() {
        val intent = Intent(getApplication(), DropOffVpnService::class.java).apply {
            action = DropOffVpnService.ACTION_DISCONNECT
        }
        runCatching { getApplication<Application>().startService(intent) }
            .onFailure {
                mutable.value = mutable.value.copy(error = "Не удалось остановить VPN: ${it.message}")
                recordEvent("VPN stop request failed", it.javaClass.simpleName, "ERROR")
            }
    }

    /** Deliberate 5-second hold: terminate managed runtimes and recover a clean VPN state. */
    fun forceResetRuntime() {
        val intent = Intent(getApplication(), DropOffVpnService::class.java).apply {
            action = DropOffVpnService.ACTION_FORCE_RESET
        }
        runCatching { ContextCompat.startForegroundService(getApplication(), intent) }
            .onSuccess {
                mutable.value = mutable.value.copy(
                    vpn = VpnState(VpnState.Status.STOPPING, "Аварийный сброс Xray / Arti / VPN"),
                    notice = "Запрошен аварийный сброс runtime. Приложение может перезапуститься, если обычная остановка не сработает.",
                    error = null,
                )
                recordEvent("Emergency runtime reset requested", "User held Connect button for five seconds", "WARN")
            }
            .onFailure {
                mutable.value = mutable.value.copy(error = "Не удалось запустить аварийный сброс: ${it.message}")
                recordEvent("Emergency runtime reset request failed", it.javaClass.simpleName, "ERROR")
            }
    }

    fun exportSelectedNodeQr() {
        val current = mutable.value
        val node = current.nodes.firstOrNull { it.tag == current.selectedTag } ?: current.nodes.firstOrNull()
        if (node == null) {
            mutable.value = current.copy(error = "Нет узла для экспорта")
            return
        }
        viewModelScope.launch {
            try {
                val nodeConfig = JSONObject().put("outbounds", JSONArray().put(JSONObject(node.outboundJson).put("tag", node.tag)))
                val result = withContext(Dispatchers.IO) {
                    bridge.invoke("convertXrayJsonToShareLinks", JSONObject().put("xrayJson", nodeConfig.toString()))
                }
                val payload = result.optString("links").trim()
                require(payload.isNotBlank()) { "libXray не смог сформировать share link для этого узла" }
                require(payload.toByteArray(Charsets.UTF_8).size <= QrCodeTools.MAX_QR_PAYLOAD_BYTES) {
                    "Share link слишком велик для одного QR-кода"
                }
                mutable.value = mutable.value.copy(qrExportPayload = payload, error = null)
                recordEvent("Node exported to QR", node.protocol.uppercase())
            } catch (e: Exception) {
                mutable.value = mutable.value.copy(error = "QR export: ${e.message ?: e.javaClass.simpleName}")
                recordEvent("QR export failed", e.javaClass.simpleName, "ERROR")
            }
        }
    }

    fun saveQrToGallery() {
        val payload = mutable.value.qrExportPayload ?: return
        viewModelScope.launch {
            runCatching { withContext(Dispatchers.IO) { QrCodeTools.saveToGallery(getApplication(), payload) } }
                .onSuccess { mutable.value = mutable.value.copy(notice = "QR сохранён в Pictures/DROP-OFF") }
                .onFailure { mutable.value = mutable.value.copy(error = it.message ?: "Не удалось сохранить QR") }
        }
    }

    fun shareQrPayload() {
        val payload = mutable.value.qrExportPayload ?: return
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, payload)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        runCatching {
            getApplication<Application>().startActivity(Intent.createChooser(intent, "Share DROP//OFF node").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }.onFailure { mutable.value = mutable.value.copy(error = "Не удалось открыть share sheet: ${it.message}") }
    }

    fun shareQrImage() {
        val payload = mutable.value.qrExportPayload ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            mutable.value = mutable.value.copy(error = "Общий доступ к QR PNG поддерживается на Android 10+; используй ссылку")
            return
        }
        viewModelScope.launch {
            runCatching {
                val uri = withContext(Dispatchers.IO) { QrCodeTools.saveToGallery(getApplication(), payload) }
                val intent = Intent(Intent.ACTION_SEND).apply {
                    type = "image/png"
                    putExtra(Intent.EXTRA_STREAM, uri)
                    clipData = android.content.ClipData.newUri(getApplication<Application>().contentResolver, "DROP//OFF QR", uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                getApplication<Application>().startActivity(Intent.createChooser(intent, "Share DROP//OFF QR").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }.onFailure { mutable.value = mutable.value.copy(error = "Не удалось поделиться QR PNG: ${it.message}") }
        }
    }

    fun closeQrExport() { mutable.value = mutable.value.copy(qrExportPayload = null) }

    fun setPingMethod(method: PingMethod) {
        mutable.value = mutable.value.copy(pingMethod = method, notice = "Метод проверки сохранён")
        secureStore.putString(KEY_PING_METHOD, method.name)
        recordEvent("Observatory probe method changed", method.name)
    }

    fun setObservatoryMode(mode: ObservatoryMode) {
        mutable.value = mutable.value.copy(observatoryMode = mode, notice = "Режим подключения: ${mode.title}")
        secureStore.putString(KEY_OBSERVATORY_MODE, mode.name)
        recordEvent("Observatory mode changed", mode.name)
    }

    fun testSelectedNode() {
        val current = mutable.value
        val node = current.nodes.firstOrNull { it.tag == current.selectedTag } ?: current.nodes.firstOrNull()
        if (node == null) {
            mutable.value = current.copy(error = "Нет узла для диагностики")
            return
        }
        val groupId = current.selectedGroupId ?: LOCAL_PROBE_GROUP
        runNodeProbe(groupId, listOf(node), rounds = 1)
    }

    fun testAllCurrentNodes() {
        val current = mutable.value
        runNodeProbe(current.selectedGroupId ?: LOCAL_PROBE_GROUP, current.nodes, rounds = 1)
    }

    /** Runs one probe round for every stored profile, keeping result keys profile-scoped. */
    fun testAllProfiles() {
        val current = mutable.value
        if (current.vpn.status != VpnState.Status.DISCONNECTED) {
            mutable.value = current.copy(error = "Проверка профилей доступна только после полного отключения VPN")
            return
        }
        if (current.isTestingLatency) return
        val groups = current.subscriptionGroups.filter { it.nodes.isNotEmpty() }
        if (groups.isEmpty()) {
            mutable.value = current.copy(error = "Нет профилей с узлами для проверки")
            return
        }
        val total = groups.sumOf { it.nodes.size }
        val activeKeys = groups.flatMap { group -> group.nodes.map { nodeProbeKey(group.id, it.tag) } }.toSet()
        val method = current.pingMethod
        mutable.value = current.copy(
            isTestingLatency = true, probingNodeKeys = activeKeys, probeProgress = 0,
            probeTotal = total, error = null, notice = null,
        )
        viewModelScope.launch {
            try {
                val results = mutableListOf<NodeProbeResult>()
                var completedOffset = 0
                groups.forEach { group ->
                    var groupProgressTotal = group.nodes.size
                    val groupResults = withContext(Dispatchers.IO) {
                        observatoryEngine.probeAdaptive(group.nodes, group.id, current.dnsSettings, method, 1, current.connectionProfiles) { completed, groupTotal ->
                            groupProgressTotal = groupTotal
                            mutable.update { it.copy(probeProgress = completedOffset + completed, probeTotal = completedOffset + groupTotal) }
                        }
                    }
                    results += groupResults
                    completedOffset += groupProgressTotal
                    mutable.value = mutable.value.copy(probeProgress = completedOffset, probeTotal = completedOffset)
                }
                val merged = mutable.value.probeResults.toMutableMap()
                results.forEach { merged[nodeProbeKey(it.groupId, it.nodeTag)] = it }
                val updatedProfiles = mutable.value.connectionProfiles.toMutableMap()
                results.forEach { result -> if (result.connectionProfile != null) {
                    val node = groups.firstOrNull { it.id == result.groupId }?.nodes?.firstOrNull { it.tag == result.nodeTag }
                    if (node != null) updatedProfiles[ConnectionProfilePolicy.key(node)] = result.connectionProfile
                } }
                if (updatedProfiles != mutable.value.connectionProfiles) secureStore.putString(KEY_CONNECTION_PROFILES, JSONObject().apply { updatedProfiles.forEach { (key, profile) -> put(key, profile.toJson()) } }.toString())
                val reachable = results.count { it.isReachable }
                val best = results.mapNotNull { it.medianLatencyMs }.minOrNull()
                val summary = buildString {
                    append("Профили: ${groups.size} · ${reachable}/${results.size} узлов доступны")
                    if (best != null) append(" · лучший RTT $best ms")
                    append(" · ${method.title}")
                }
                mutable.value = mutable.value.copy(
                    isTestingLatency = false, probingNodeKeys = emptySet(), probeResults = merged,
                    connectionProfiles = updatedProfiles,
                    lastLatencyMs = best, lastProbeAt = System.currentTimeMillis(),
                    lastProbeSummary = summary, notice = summary, error = null,
                )
                recordEvent("Observatory profile scan complete", summary)
            } catch (error: Exception) {
                mutable.value = mutable.value.copy(
                    isTestingLatency = false, probingNodeKeys = emptySet(),
                    error = "Проверка профилей не завершена: ${error.message ?: error.javaClass.simpleName}",
                )
                recordEvent("Observatory profile scan failed", error.javaClass.simpleName, "ERROR")
            }
        }
    }

    fun testSubscriptionGroup(groupId: String) {
        val group = mutable.value.subscriptionGroups.firstOrNull { it.id == groupId } ?: return
        runNodeProbe(group.id, group.nodes, rounds = 1)
    }

    fun testNode(groupId: String?, nodeTag: String) {
        val current = mutable.value
        val group = current.subscriptionGroups.firstOrNull { it.id == groupId }
        val node = group?.nodes?.firstOrNull { it.tag == nodeTag }
            ?: current.nodes.firstOrNull { it.tag == nodeTag }
            ?: return
        runNodeProbe(groupId ?: current.selectedGroupId ?: LOCAL_PROBE_GROUP, listOf(node), rounds = 1)
    }

    /** Called by the Home connection button; Smart modes probe and select before VPN startup. */
    fun prepareConnection(onReady: () -> Unit) {
        val current = mutable.value
        val mode = current.observatoryMode
        if (current.isTestingLatency) {
            mutable.value = current.copy(error = "Дождись завершения Observatory scan перед запуском VPN")
            return
        }
        if (mode == ObservatoryMode.MANUAL) {
            if (current.nodes.isEmpty()) { mutable.value = current.copy(error = "Сначала импортируй профиль или узел"); return }
            val selected = current.nodes.firstOrNull { it.tag == current.selectedTag } ?: current.nodes.first()
            runNodeProbe(current.selectedGroupId ?: LOCAL_PROBE_GROUP, listOf(selected), rounds = 1) { onReady() }
            return
        }
        if (current.vpn.status != VpnState.Status.DISCONNECTED) {
            mutable.value = current.copy(error = "Автоподбор выполняется только при полностью отключённом VPN")
            return
        }
        if (current.nodes.isEmpty()) {
            mutable.value = current.copy(error = "Нет узлов для автоматического выбора")
            return
        }
        if (current.torSettings.enabled && current.torSettings.mode == TorConnectionMode.TOR_DIRECT) {
            mutable.value = current.copy(notice = "Tor Direct: Smart Select пропущен, proxy-узлы не участвуют в маршруте")
            onReady()
            return
        }
        if (current.chainTags.isNotEmpty()) {
            mutable.value = current.copy(error = "Автоподбор single-node несовместим с активной Proxy Chain. Выбери Manual или отключи цепочку.")
            return
        }
        if (current.torSettings.enabled && current.torSettings.mode == TorConnectionMode.TOR_TO_PROXY) {
            mutable.value = current.copy(error = "Smart Select пока не измеряет маршрут через Arti. Для Tor → Proxy используй Manual.")
            return
        }
        val groupId = current.selectedGroupId ?: LOCAL_PROBE_GROUP
        runNodeProbe(groupId, current.nodes, rounds = mode.rounds) { results ->
            val candidate = ObservatorySelectionPolicy.choose(results, mode)
            if (candidate == null) {
                mutable.value = mutable.value.copy(
                    error = "Автоподбор не нашёл стабильный доступный узел. Проверь метод ping или выбери Manual.",
                )
                recordEvent("Smart Select failed", "No eligible node for ${mode.name}", "ERROR")
                return@runNodeProbe
            }
            selectNode(candidate.nodeTag)
            mutable.value = mutable.value.copy(
                notice = "${mode.title}: выбран ${candidate.nodeTag} · ${candidate.medianLatencyMs ?: "—"} ms · loss ${candidate.packetLossPercent}%",
            )
            recordEvent("Smart Select chose node", "${candidate.medianLatencyMs ?: -1} ms · ${candidate.packetLossPercent}% loss")
            onReady()
        }
    }

    private fun runNodeProbe(
        groupId: String,
        nodes: List<ProxyNode>,
        rounds: Int,
        onCompleted: ((List<NodeProbeResult>) -> Unit)? = null,
    ) {
        val current = mutable.value
        if (current.vpn.status != VpnState.Status.DISCONNECTED) {
            mutable.value = current.copy(error = "Проверка узлов доступна только после полного отключения VPN")
            return
        }
        if (current.isTestingLatency) return
        if (nodes.isEmpty()) {
            mutable.value = current.copy(error = "В выбранном профиле нет узлов для проверки")
            return
        }

        val activeKeys = nodes.map { nodeProbeKey(groupId, it.tag) }.toSet()
        val method = current.pingMethod
        mutable.value = current.copy(
            isTestingLatency = true,
            probingNodeKeys = activeKeys,
            probeProgress = 0,
            probeTotal = nodes.size * rounds,
            error = null,
            notice = null,
        )
        viewModelScope.launch {
            try {
                val results = withContext(Dispatchers.IO) {
                    observatoryEngine.probeAdaptive(nodes, groupId, current.dnsSettings, method, rounds, current.connectionProfiles) { completed, total ->
                        mutable.update { it.copy(probeProgress = completed, probeTotal = total) }
                    }
                }
                val merged = mutable.value.probeResults.toMutableMap()
                results.forEach { merged[nodeProbeKey(groupId, it.nodeTag)] = it }
                val updatedProfiles = mutable.value.connectionProfiles.toMutableMap()
                results.forEach { result ->
                    if (result.connectionProfile != null) nodes.firstOrNull { it.tag == result.nodeTag }?.let { node -> updatedProfiles[ConnectionProfilePolicy.key(node)] = result.connectionProfile }
                }
                if (updatedProfiles != mutable.value.connectionProfiles) secureStore.putString(KEY_CONNECTION_PROFILES, JSONObject().apply { updatedProfiles.forEach { (key, profile) -> put(key, profile.toJson()) } }.toString())
                val reachable = results.count { it.isReachable }
                val best = results.mapNotNull { it.medianLatencyMs }.minOrNull()
                val summary = buildString {
                    append("$reachable/${results.size} доступно")
                    if (best != null) append(" · лучший RTT $best ms")
                    append(" · ${method.title}")
                }
                mutable.value = mutable.value.copy(
                    isTestingLatency = false,
                    probingNodeKeys = emptySet(),
                    probeResults = merged,
                    connectionProfiles = updatedProfiles,
                    lastLatencyMs = if (results.size == 1) results.first().medianLatencyMs else best,
                    lastProbeAt = System.currentTimeMillis(),
                    lastProbeSummary = summary,
                    notice = summary,
                    error = null,
                )
                recordEvent("Observatory scan complete", summary)
                onCompleted?.invoke(results)
            } catch (error: Exception) {
                mutable.value = mutable.value.copy(
                    isTestingLatency = false,
                    probingNodeKeys = emptySet(),
                    error = "Проверка узлов не завершена: ${error.message ?: error.javaClass.simpleName}",
                )
                recordEvent("Observatory scan failed", error.javaClass.simpleName, "ERROR")
            }
        }
    }

    fun shareDiagnostics() {
        val current = mutable.value
        val report = buildString {
            appendLine("DROP//OFF Mobile diagnostic report")
            appendLine("Generated: ${java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ssXXX", java.util.Locale.ROOT).format(java.util.Date())}")
            appendLine("App version: ${runCatching { getApplication<Application>().packageManager.getPackageInfo(getApplication<Application>().packageName, 0).versionName }.getOrNull() ?: "unknown"}")
            appendLine("Android API: ${Build.VERSION.SDK_INT}")
            appendLine("VPN state: ${current.vpn.status.name}")
            appendLine("Xray core: ${current.xrayVersion}")
            appendLine("Network: ${current.networkSummary}")
            appendLine("Nodes: ${current.nodes.size}")
            appendLine("Subscription provider: ${current.subscriptionProvider.name}")
            appendLine("DNS provider: ${current.dnsSettings.provider.name}")
            appendLine("Per-app mode: ${current.appRoutingMode.name}")
            appendLine("Selected app count: ${current.selectedPackages.size}")
            appendLine("Tracker protection: ${current.trackerProtection}")
            appendLine("Tracker domain count: ${runCatching { TrackerDomainPolicy.normalize(current.trackerDomainsText).size }.getOrDefault(-1)}")
            appendLine("Proxy chain hops: ${current.chainTags.size}")
            appendLine("Tor enabled: ${current.torSettings.enabled}")
            appendLine("Arti runtime bundled: ${current.torRuntimeBundled}")
            appendLine("Traffic counters: ${current.trafficUploadBytes} up / ${current.trafficDownloadBytes} down")
            appendLine("Advanced routing rules: ${runCatching { digital.dropoff.mobile.routing.AdvancedRoutingPolicy.parse(current.advancedRoutingText, current.nodes.map { it.tag }.toSet() + setOf("dropoff-tor", "dropoff-direct", "dropoff-block")).size }.getOrDefault(-1)}")
            appendLine()
            appendLine("Recent local events (secrets and URLs removed):")
            current.diagnostics.take(MAX_DIAGNOSTIC_EVENTS).forEach { event ->
                // Event details are intentionally omitted: they may contain a node tag,
                // endpoint, or user-generated text even after URL/key scrubbing.
                appendLine(event.toReportLine())
            }
        }
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, "DROP//OFF diagnostic report")
            putExtra(Intent.EXTRA_TEXT, report)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        runCatching {
            getApplication<Application>().startActivity(
                Intent.createChooser(intent, "Share diagnostic report").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            recordEvent("Diagnostic report shared", "Redacted report · ${current.diagnostics.size} events")
        }.onFailure {
            mutable.value = mutable.value.copy(error = "Не удалось открыть share sheet: ${it.message}")
        }
    }

    fun refreshDiagnostics() {
        viewModelScope.launch {
            val app = getApplication<Application>()
            val network = withContext(Dispatchers.IO) {
                runCatching {
                    val manager = app.getSystemService(ConnectivityManager::class.java)
                    val active = manager.activeNetwork ?: return@runCatching "No active network"
                    val caps = manager.getNetworkCapabilities(active) ?: return@runCatching "Network capabilities unavailable"
                    val transports = buildList {
                        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) add("Wi-Fi")
                        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) add("Cellular")
                        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) add("Ethernet")
                        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) add("VPN")
                    }.ifEmpty { listOf("Other") }.joinToString(" + ")
                    "$transports · ${if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) "Validated" else "Not validated"}"
                }.getOrDefault("Network state unavailable")
            }
            val version = withContext(Dispatchers.IO) { runCatching { bridge.version() }.getOrDefault("Unavailable") }
            mutable.value = mutable.value.copy(networkSummary = network, xrayVersion = version, torRuntimeBundled = artiRuntime.isBundled(), torPtHelperBundled = artiRuntime.isPluggableTransportBundled(), torRuntimeDiagnostic = artiRuntime.diagnostic())
        }
    }

    fun clearMessage() { mutable.value = mutable.value.copy(error = null, notice = null) }

    private fun loadInstalledApps() {
        viewModelScope.launch {
            val apps = withContext(Dispatchers.IO) {
                runCatching {
                    val pm = getApplication<Application>().packageManager
                    val flags = if (Build.VERSION.SDK_INT >= 33) {
                        PackageManager.ApplicationInfoFlags.of(0L)
                    } else null
                    @Suppress("DEPRECATION")
                    val installed = if (flags != null) pm.getInstalledApplications(flags) else pm.getInstalledApplications(0)
                    installed.asSequence()
                        .filter { it.packageName != getApplication<Application>().packageName }
                        .filter { pm.getLaunchIntentForPackage(it.packageName) != null }
                        .map { info ->
                            InstalledApp(
                                packageName = info.packageName,
                                label = runCatching { pm.getApplicationLabel(info).toString() }.getOrDefault(info.packageName),
                                isSystem = info.flags and ApplicationInfo.FLAG_SYSTEM != 0,
                            )
                        }
                        .sortedWith(compareBy<InstalledApp> { it.label.lowercase() }.thenBy { it.packageName })
                        .toList()
                }.getOrDefault(emptyList())
            }
            mutable.value = mutable.value.copy(installedApps = apps)
            recordEvent("Application inventory loaded", "${apps.size} launchable apps · local only")
        }
    }

    private fun persistSubscriptionGroups(groups: List<SubscriptionGroup>) {
        secureStore.putString(KEY_GROUPS, JSONArray().apply { groups.forEach { put(it.toJson()) } }.toString())
    }

    private fun persistSuccessfulImport(url: String, provider: SubscriptionProvider, metadata: SubscriptionMetadata, nodes: List<ProxyNode>) {
        secureStore.putString(KEY_SUBSCRIPTION_URL, url)
        secureStore.putString(KEY_PROVIDER, provider.name)
        secureStore.putString(KEY_NODES, nodes.toJsonArray().toString())
        secureStore.putString(KEY_METADATA, metadata.toJson().toString())
        secureStore.putString(KEY_SELECTED_TAG, nodes.first().tag)
        secureStore.putString(KEY_LAST_REFRESH_AT, System.currentTimeMillis().toString())
        secureStore.putString(KEY_SELECTED_GROUP, mutable.value.selectedGroupId ?: "")
        secureStore.putString(KEY_CHAIN_TAGS, "[]")
    }

    private fun persistDns(settings: DnsSettings) { secureStore.putString(KEY_DNS_SETTINGS, settings.toJson()) }
    private fun persistTorSettings(settings: TorSettings) {
        // Listener ports are runtime endpoints, not user preferences. Do not persist them.
        secureStore.putString(KEY_TOR_SETTINGS, org.json.JSONObject()
            .put("enabled", settings.enabled)
            .put("bridgesText", settings.bridgesText)
            .put("mode", settings.mode.name)
            .put("transport", settings.transport.name).toString())
    }

    private fun persistPackages(packages: Set<String>) {
        secureStore.putString(KEY_SELECTED_PACKAGES, JSONArray(AppRoutingPolicy.normalize(packages)).toString())
    }

    private fun loadGuardLockout(): GuardLockoutPolicy.State = runCatching {
        val json = JSONObject(secureStore.getString(KEY_GUARD_LOCKOUT) ?: "{}")
        GuardLockoutPolicy.State(
            failedAttempts = json.optInt("failedAttempts", 0).coerceIn(0, 9),
            blockedUntilEpochMs = json.optLong("blockedUntilEpochMs", 0L).coerceAtLeast(0L),
        )
    }.getOrDefault(GuardLockoutPolicy.reset())

    private fun persistGuardLockout(state: GuardLockoutPolicy.State) {
        secureStore.putString(
            KEY_GUARD_LOCKOUT,
            JSONObject()
                .put("failedAttempts", state.failedAttempts)
                .put("blockedUntilEpochMs", state.blockedUntilEpochMs)
                .toString(),
        )
    }

    private fun resetGuardLockout() {
        guardLockout = GuardLockoutPolicy.reset()
        secureStore.remove(KEY_GUARD_LOCKOUT)
    }

    fun refreshRuntimeLogs() {
        if (mutable.value.isLoadingLogs) return
        mutable.update { it.copy(isLoadingLogs = true) }
        viewModelScope.launch {
            try {
                val snapshot = withContext(Dispatchers.IO) {
                    RuntimeLogStore.read(getApplication<Application>())
                }
                mutable.update {
                    it.copy(
                        appLogText = snapshot.appLog,
                        artiLogText = snapshot.artiLog,
                        logcatText = snapshot.logcat,
                        logcatStatus = snapshot.logcatStatus,
                        logsRefreshedAt = System.currentTimeMillis(),
                        isLoadingLogs = false,
                    )
                }
            } catch (error: Exception) {
                mutable.update {
                    it.copy(
                        logcatStatus = "Ошибка чтения логов: ${error.message ?: error.javaClass.simpleName}",
                        isLoadingLogs = false,
                    )
                }
                recordEvent("Runtime log read failed", error.javaClass.simpleName, "ERROR")
            }
        }
    }

    fun clearApplicationLog() {
        viewModelScope.launch {
            try {
                withContext(Dispatchers.IO) {
                    RuntimeLogStore.clearApplicationLog(getApplication<Application>())
                }
                recordEvent("Application log cleared", "Only DROP//OFF app log files were removed")
                refreshRuntimeLogs()
            } catch (error: Exception) {
                mutable.value = mutable.value.copy(error = "Не удалось очистить журнал: ${error.message}")
            }
        }
    }

    fun shareRuntimeLogs() {
        val current = mutable.value
        val report = buildString {
            appendLine("DROP//OFF runtime logs")
            appendLine("Generated: ${java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ssXXX", java.util.Locale.ROOT).format(java.util.Date())}")
            appendLine("App version: ${runCatching { getApplication<Application>().packageManager.getPackageInfo(getApplication<Application>().packageName, 0).versionName }.getOrNull() ?: "unknown"}")
            appendLine("Android API: ${Build.VERSION.SDK_INT}")
            appendLine()
            appendLine("=== APP LOG ===")
            appendLine(current.appLogText)
            appendLine()
            appendLine("=== ARTI LOG ===")
            appendLine(current.artiLogText)
            appendLine()
            appendLine("=== LOGCAT · CURRENT PID ===")
            appendLine(current.logcatStatus)
            appendLine(current.logcatText)
        }
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, "DROP//OFF runtime logs")
            putExtra(Intent.EXTRA_TEXT, report.take(400_000))
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        runCatching {
            getApplication<Application>().startActivity(
                Intent.createChooser(intent, "Share runtime logs").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }.onFailure {
            mutable.value = mutable.value.copy(error = "Не удалось открыть share sheet: ${it.message}")
        }
    }

    private fun recordEvent(title: String, detail: String = "", level: String = "INFO") {
        // A user action after the wipe starts a fresh local session; the PANIC_WIPED
        // service event itself is handled before this function and never recreates state.
        if (panicWipeCompleted) panicWipeCompleted = false
        val event = DiagnosticEvent(System.currentTimeMillis(), level, title.take(80), redactDiagnostic(detail).take(180))
        val events = (listOf(event) + mutable.value.diagnostics).take(MAX_DIAGNOSTIC_EVENTS)
        mutable.value = mutable.value.copy(diagnostics = events)
        secureStore.putString(KEY_DIAGNOSTIC_EVENTS, JSONArray().apply { events.forEach { put(it.toJson()) } }.toString())
        RuntimeLogStore.append(getApplication<Application>(), level, "EventJournal", "${event.title} · ${event.detail}")
    }

    private fun redactDiagnostic(value: String): String = RuntimeLogStore.redact(value)

    private fun loadInitialState(): MainUiState {
        val nodes = runCatching {
            val raw = secureStore.getString(KEY_NODES)
            if (raw.isNullOrBlank()) emptyList() else {
                val array = JSONArray(raw)
                (0 until array.length()).mapNotNull { index -> array.optJSONObject(index)?.let(ProxyNode::fromJson) }
            }
        }.getOrDefault(emptyList())
        val storedGroups = runCatching {
            val array = JSONArray(secureStore.getString(KEY_GROUPS) ?: "[]")
            (0 until array.length()).mapNotNull { index -> array.optJSONObject(index)?.let { SubscriptionGroup.fromJson(it) } }
        }.getOrDefault(emptyList())
        val legacyUrl = secureStore.getString(KEY_SUBSCRIPTION_URL)
        val groups = if (storedGroups.isNotEmpty()) storedGroups else if (!legacyUrl.isNullOrBlank() && nodes.isNotEmpty()) {
            listOf(SubscriptionGroup("legacy", "Subscription", legacyUrl,
                runCatching { secureStore.getString(KEY_METADATA)?.let { SubscriptionMetadata.fromJson(JSONObject(it)) } }.getOrNull() ?: SubscriptionMetadata(),
                nodes, secureStore.getString(KEY_LAST_REFRESH_AT)?.toLongOrNull() ?: 0L)).also(::persistSubscriptionGroups)
        } else emptyList()
        val activeGroupId = secureStore.getString(KEY_SELECTED_GROUP)?.takeIf { id -> groups.any { it.id == id } } ?: groups.firstOrNull()?.id
        val activeGroup = groups.firstOrNull { it.id == activeGroupId }
        val activeNodes = activeGroup?.nodes ?: nodes
        val metadata = if (activeGroup?.url?.startsWith("local://") == true) null else activeGroup?.metadata ?: runCatching { secureStore.getString(KEY_METADATA)?.let { SubscriptionMetadata.fromJson(JSONObject(it)) } }.getOrNull()
        val provider = runCatching { SubscriptionProvider.valueOf(secureStore.getString(KEY_PROVIDER) ?: "AUTO") }.getOrDefault(SubscriptionProvider.AUTO)
        val selected = secureStore.getString(KEY_SELECTED_TAG)?.takeIf { tag -> activeNodes.any { it.tag == tag } } ?: activeNodes.firstOrNull()?.tag
        val packages = runCatching {
            val json = JSONArray(secureStore.getString(KEY_SELECTED_PACKAGES) ?: "[]")
            (0 until json.length()).mapNotNull { json.optString(it).takeIf(String::isNotBlank) }.toSet()
        }.getOrDefault(emptySet())
        val chain = runCatching {
            val json = JSONArray(secureStore.getString(KEY_CHAIN_TAGS) ?: "[]")
            (0 until json.length()).mapNotNull { json.optString(it).takeIf { tag -> activeNodes.any { node -> node.tag == tag } } }
        }.getOrDefault(emptyList())
        val domains = secureStore.getString(KEY_TRACKER_DOMAINS) ?: TrackerDomainPolicy.toMultiline(TrackerDomainPolicy.DEFAULT_DOMAINS)
        val events = runCatching {
            val json = JSONArray(secureStore.getString(KEY_DIAGNOSTIC_EVENTS) ?: "[]")
            (0 until json.length()).mapNotNull { json.optJSONObject(it)?.let(DiagnosticEvent::fromJson) }
        }.getOrDefault(emptyList())
        val lastRefresh = secureStore.getString(KEY_LAST_REFRESH_AT)?.toLongOrNull()
        val torJson = runCatching { JSONObject(secureStore.getString(KEY_TOR_SETTINGS) ?: "{}") }.getOrDefault(JSONObject())
        val torSettings = TorSettings(
            enabled = torJson.optBoolean("enabled", false),
            bridgesText = torJson.optString("bridgesText", ""),
            // Existing P3.3 preferences with a bridge string remain vanilla-bridge profiles.
            transport = runCatching {
                TorTransportMode.valueOf(torJson.optString("transport", if (torJson.optString("bridgesText").isNotBlank()) "BRIDGE" else "DIRECT"))
            }.getOrDefault(TorTransportMode.DIRECT),
            // Legacy persisted ports are deliberately ignored; listener ports rotate per session.
            mode = runCatching { TorConnectionMode.valueOf(torJson.optString("mode", if (torJson.optBoolean("enabled")) "TOR_DIRECT" else "DISABLED")) }.getOrDefault(TorConnectionMode.TOR_DIRECT),
        )
        val guardEnabled = secureStore.getString(KEY_GUARD_ENABLED).toBoolean() &&
            secureStore.getString(KEY_GUARD_PIN_SALT) != null && secureStore.getString(KEY_GUARD_PIN_HASH) != null
        return MainUiState(
            nodes = activeNodes,
            subscriptionGroups = groups,
            selectedGroupId = activeGroupId,
            selectedTag = chain.lastOrNull() ?: selected,
            chainTags = chain,
            metadata = metadata,
            subscriptionUrlSet = activeGroup?.url?.startsWith("https://", ignoreCase = true) == true || (activeGroup == null && secureStore.getString(KEY_SUBSCRIPTION_URL) != null),
            subscriptionProvider = provider,
            appRoutingMode = AppRoutingMode.fromStored(secureStore.getString(KEY_APP_ROUTING_MODE)),
            selectedPackages = packages,
            dnsSettings = dnsSettingsFromJson(secureStore.getString(KEY_DNS_SETTINGS)),
            pingMethod = PingMethod.fromStored(secureStore.getString(KEY_PING_METHOD)),
            observatoryMode = ObservatoryMode.fromStored(secureStore.getString(KEY_OBSERVATORY_MODE)),
            trackerProtection = secureStore.getString(KEY_TRACKER_ENABLED).toBoolean(),
            trackerDomainsText = domains,
            lastRefreshAt = lastRefresh,
            diagnostics = events,
            torSettings = torSettings,
            torRuntimeBundled = artiRuntime.isBundled(),
            torPtHelperBundled = artiRuntime.isPluggableTransportBundled(),
            torRuntimeDiagnostic = artiRuntime.diagnostic(),
            advancedRoutingText = secureStore.getString(KEY_ADVANCED_ROUTING) ?: "",
            connectionProfiles = runCatching { val json = JSONObject(secureStore.getString(KEY_CONNECTION_PROFILES) ?: "{}"); buildMap { json.keys().forEach { key -> json.optJSONObject(key)?.let { put(key, ConnectionProfile.fromJson(it)) } } } }.getOrDefault(emptyMap()),
            sniffingRouteOnly = secureStore.getString(KEY_SNIFFING_ROUTE_ONLY)?.toBooleanStrictOrNull() ?: true,
            guardEnabled = guardEnabled,
            guardLocked = guardEnabled,
        )
    }

    private companion object {
        const val KEY_SUBSCRIPTION_URL = "subscription_url"
        const val KEY_PROVIDER = "subscription_provider"
        const val KEY_GROUPS = "subscription_groups"
        const val KEY_SELECTED_GROUP = "selected_subscription_group"
        const val KEY_NODES = "parsed_nodes"
        const val KEY_METADATA = "subscription_metadata"
        const val KEY_SELECTED_TAG = "selected_node_tag"
        const val KEY_APP_ROUTING_MODE = "app_routing_mode"
        const val KEY_SELECTED_PACKAGES = "app_routing_packages"
        const val KEY_DNS_SETTINGS = "dns_settings"
        const val KEY_PING_METHOD = "observatory_ping_method"
        const val KEY_OBSERVATORY_MODE = "observatory_connection_mode"
        const val LOCAL_PROBE_GROUP = "local"
        const val LOCAL_SHARE_LINKS_GROUP = "local-share-links"
        const val KEY_TRACKER_ENABLED = "tracker_protection_enabled"
        const val KEY_TRACKER_DOMAINS = "tracker_domains"
        const val KEY_CHAIN_TAGS = "proxy_chain_tags"
        const val KEY_LAST_REFRESH_AT = "last_refresh_at"
        const val KEY_DIAGNOSTIC_EVENTS = "diagnostic_events"
        const val KEY_TOR_SETTINGS = "tor_settings"
        const val KEY_ADVANCED_ROUTING = "advanced_routing_rules"
        const val KEY_CONNECTION_PROFILES = "connection_profiles_v1"
        const val KEY_SNIFFING_ROUTE_ONLY = "sniffing_route_only"
        const val KEY_GUARD_ENABLED = "guard_enabled"
        const val KEY_GUARD_PIN_SALT = "guard_pin_salt"
        const val KEY_GUARD_PIN_HASH = "guard_pin_hash"
        const val KEY_GUARD_LOCKOUT = "guard_lockout"
        const val MAX_DIAGNOSTIC_EVENTS = 100
        const val PING_TEST_URL = "https://www.gstatic.com/generate_204"
    }
}
