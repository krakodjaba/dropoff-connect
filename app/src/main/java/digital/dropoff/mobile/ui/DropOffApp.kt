package digital.dropoff.mobile.ui

import android.os.Build
import android.content.Context
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.withTimeoutOrNull
import digital.dropoff.mobile.core.XrayConfigFactory
import digital.dropoff.mobile.connection.ConnectionProfile
import digital.dropoff.mobile.connection.ConnectionProfilePolicy
import digital.dropoff.mobile.data.ProxyNode
import digital.dropoff.mobile.data.SubscriptionProvider
import digital.dropoff.mobile.tor.TorConnectionMode
import digital.dropoff.mobile.tor.TorSettings
import digital.dropoff.mobile.tor.TorTransportMode
import digital.dropoff.mobile.routing.AdvancedRoutingPolicy
import digital.dropoff.mobile.data.VpnState
import digital.dropoff.mobile.diagnostics.DiagnosticEvent
import digital.dropoff.mobile.diagnostics.PingMethod
import digital.dropoff.mobile.diagnostics.ObservatoryMode
import digital.dropoff.mobile.diagnostics.NodeProbeResult
import digital.dropoff.mobile.diagnostics.nodeProbeKey
import digital.dropoff.mobile.privacy.DnsProvider
import digital.dropoff.mobile.qr.QrCodeTools
import digital.dropoff.mobile.routing.AppRoutingMode
import digital.dropoff.mobile.routing.InstalledApp
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private val lightThemeState = mutableStateOf(false)
private val accentThemeState = mutableStateOf("sage")

private val Acid: Color get() = when (accentThemeState.value) {
    "blue" -> if (lightThemeState.value) Color(0xFF416F91) else Color(0xFF8CB9D8)
    "amber" -> if (lightThemeState.value) Color(0xFF8A6A32) else Color(0xFFD4B477)
    else -> if (lightThemeState.value) Color(0xFF587B5D) else Color(0xFFA8C69A)
}
private val Cyan: Color get() = if (lightThemeState.value) Color(0xFF3D777C) else Color(0xFF86BDBB)
private val Muted: Color get() = if (lightThemeState.value) Color(0xFF68756E) else Color(0xFFA1AEAA)
private val Panel: Color get() = if (lightThemeState.value) Color(0xFFFFFFFF) else Color(0xFF1A2223)
private val PanelRaised: Color get() = if (lightThemeState.value) Color(0xFFEAF0EB) else Color(0xFF252F30)
private val Border: Color get() = if (lightThemeState.value) Color(0xFFD5DED7) else Color(0xFF35413D)
private val Background: Color get() = if (lightThemeState.value) Color(0xFFF3F6F2) else Color(0xFF101615)
private val TextPrimary: Color get() = if (lightThemeState.value) Color(0xFF202A24) else Color(0xFFE7ECE8)

private fun loadAppearance(context: Context) {
    val prefs = context.getSharedPreferences("dropoff_appearance", Context.MODE_PRIVATE)
    lightThemeState.value = prefs.getBoolean("light", false)
    accentThemeState.value = prefs.getString("accent", "sage") ?: "sage"
}
private fun saveAppearance(context: Context, light: Boolean = lightThemeState.value, accent: String = accentThemeState.value) {
    lightThemeState.value = light
    accentThemeState.value = accent
    context.getSharedPreferences("dropoff_appearance", Context.MODE_PRIVATE).edit()
        .putBoolean("light", light).putString("accent", accent).apply()
}

@Composable
fun DropOffApp(viewModel: MainViewModel, onConnect: () -> Unit) {
    val state by viewModel.state.collectAsState()
    val context = LocalContext.current
    LaunchedEffect(context) { loadAppearance(context) }
    val uriHandler = LocalUriHandler.current
    var tab by rememberSaveable { mutableIntStateOf(0) }
    var settingsPage by rememberSaveable { mutableIntStateOf(-1) }
    var importDialog by rememberSaveable { mutableStateOf(false) }
    val qrPicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        uri?.let(viewModel::importQrImage)
    }
    val cleanupRetryRequired = state.vpn.status == VpnState.Status.ERROR &&
        state.vpn.detail?.startsWith("VPN_STOP_FAILED:") == true
    val handleConnectionClick: () -> Unit = {
        when {
            cleanupRetryRequired -> viewModel.stopVpn()
            state.vpn.isConnected -> onConnect()
            else -> viewModel.prepareConnection(onConnect)
        }
    }

    if (state.guardLocked) {
        GuardLockScreen(state.error, viewModel::unlockGuard)
        return
    }

    Scaffold(
        containerColor = Background,
        bottomBar = {
            NavigationBar(
                containerColor = Panel,
                contentColor = TextPrimary,
                tonalElevation = 0.dp,
            ) {
                val tabs = listOf(
                    Triple("Главная", "⌂", 0),
                    Triple("Проверка", "◎", 1),
                    Triple("Подключения", "▤", 2),
                    Triple("Ещё", "···", 3),
                )
                tabs.forEach { (label, glyph, index) ->
                    NavigationBarItem(
                        selected = tab == index,
                        onClick = { tab = index; if (index != 3) settingsPage = -1 },
                        icon = {
                            Text(
                                glyph,
                                color = if (tab == index) Cyan else Muted,
                                fontSize = if (index == 3) 18.sp else 22.sp,
                                fontWeight = FontWeight.Medium,
                            )
                        },
                        label = { Text(label, fontSize = 11.sp, maxLines = 1) },
                    )
                }
            }
        },
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).padding(horizontal = 18.dp),
        ) {
            Header(tab)
            state.error?.let { MessageCard(it, true, viewModel::clearMessage) }
            state.notice?.let { MessageCard(it, false, viewModel::clearMessage) }
            Box(Modifier.fillMaxSize()) {
                when (tab) {
                    0 -> HomeScreen(
                        state = state,
                        onConnect = handleConnectionClick,
                        onEmergencyReset = viewModel::forceResetRuntime,
                        onModeChange = viewModel::setObservatoryMode,
                        onImport = { viewModel.clearMessage(); importDialog = true },
                        onRefresh = viewModel::refreshSubscription,
                        onConnections = { tab = 2 },
                        onRouting = { tab = 3; settingsPage = 0 },
                        onChain = { tab = 3; settingsPage = 1 },
                        onSecurity = { tab = 3; settingsPage = 3 },
                    )
                    1 -> ObservatoryScreen(
                        state = state,
                        onTestSelected = viewModel::testSelectedNode,
                        onTestAll = viewModel::testAllCurrentNodes,
                        onConnections = { tab = 2 },
                    )
                    2 -> NodesScreen(
                        state = state,
                        viewModel = viewModel,
                        onImport = { viewModel.clearMessage(); importDialog = true },
                    )
                    else -> {
                        if (settingsPage < 0) {
                            SettingsHubScreen(onSelect = { settingsPage = it })
                        } else {
                            Column(Modifier.fillMaxSize()) {
                                Row(
                                    Modifier.fillMaxWidth().padding(bottom = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    OutlinedButton(
                                        onClick = { settingsPage = -1 },
                                        contentPadding = PaddingValues(horizontal = 0.dp, vertical = 4.dp),
                                    ) { Text("←  Ещё", color = Cyan, fontSize = 12.sp) }
                                }
                                Box(Modifier.weight(1f)) {
                                    when (settingsPage) {
                                        0 -> RoutingScreen(state, viewModel)
                                        1 -> ChainScreen(state, viewModel)
                                        2 -> DiagnosticsScreen(state, viewModel)
                                        3 -> SecurityScreen(state, viewModel)
                                        4 -> ObservatorySettingsScreen(state, viewModel)
                                        5 -> LogsScreen(state, viewModel)
                                        6 -> AppearanceScreen()
                                        7 -> OpenSourceLicensesScreen()
                                        else -> ObservatorySettingsScreen(state, viewModel)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (importDialog) {
        ImportDialog(
            importing = state.isImporting,
            onDismiss = { if (!state.isImporting) importDialog = false },
            onPickQr = { qrPicker.launch("image/*") },
            onSubscription = { url, provider -> viewModel.importSubscription(url, provider) },
            onLinks = viewModel::importShareLinks,
        )
    }
    state.qrExportPayload?.let { payload ->
        QrExportDialog(
            payload = payload,
            onSave = viewModel::saveQrToGallery,
            onShareLink = viewModel::shareQrPayload,
            onShareImage = viewModel::shareQrImage,
            onDismiss = viewModel::closeQrExport,
        )
    }
    LaunchedEffect(state.isImporting, state.notice, state.error) {
        if (importDialog && !state.isImporting && (state.notice != null || state.error != null)) importDialog = false
    }
}

@Composable
private fun Header(tab: Int) {
    val descriptor = when (tab) {
        0 -> "ЗАЩИЩЁННОЕ ПОДКЛЮЧЕНИЕ"
        1 -> "ПРОВЕРКА СЕТИ"
        2 -> "ПРОФИЛИ И СЕРВЕРЫ"
        else -> "НАСТРОЙКИ И ИНСТРУМЕНТЫ"
    }
    Row(
        modifier = Modifier.fillMaxWidth().padding(top = 15.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("DROP", color = TextPrimary, fontWeight = FontWeight.Black, fontSize = 21.sp, letterSpacing = 1.8.sp)
                Text("//", color = Cyan, fontWeight = FontWeight.Light, fontSize = 21.sp)
                Text("OFF", color = Acid, fontWeight = FontWeight.Black, fontSize = 21.sp, letterSpacing = 1.8.sp)
            }
            Text(descriptor, color = Muted, fontSize = 10.sp, letterSpacing = 1.7.sp)
        }
        Surface(
            shape = RoundedCornerShape(50),
            color = PanelRaised,
            border = BorderStroke(1.dp, Border),
        ) {
            Row(
                Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Box(Modifier.size(6.dp).clip(CircleShape).background(Cyan))
                Text("SMART CONNECTION · P4.1", color = TextPrimary, fontSize = 9.sp, fontWeight = FontWeight.SemiBold, letterSpacing = .5.sp)
            }
        }
    }
}

@Composable
private fun HomeScreen(
    state: MainUiState,
    onConnect: () -> Unit,
    onEmergencyReset: () -> Unit,
    onModeChange: (ObservatoryMode) -> Unit,
    onImport: () -> Unit,
    onRefresh: () -> Unit,
    onConnections: () -> Unit,
    onRouting: () -> Unit,
    onChain: () -> Unit,
    onSecurity: () -> Unit,
) {
    val uriHandler = LocalUriHandler.current
    var showConnectionModes by rememberSaveable { mutableStateOf(false) }
    val coreActive = state.vpn.status == VpnState.Status.CONNECTED
    val healthStatus = state.vpn.connectivityStatus
    val connected = coreActive && healthStatus == VpnState.ConnectivityStatus.HEALTHY
    val healthFailed = coreActive && healthStatus in setOf(
        VpnState.ConnectivityStatus.INTERNET_UNAVAILABLE,
        VpnState.ConnectivityStatus.PROXY_UNREACHABLE,
    )
    val connecting = state.vpn.status == VpnState.Status.STARTING || state.vpn.status == VpnState.Status.STOPPING
    val cleanupRetryRequired = state.vpn.status == VpnState.Status.ERROR &&
        state.vpn.detail?.startsWith("VPN_STOP_FAILED:") == true
    val verifying = coreActive && healthStatus == VpnState.ConnectivityStatus.UNKNOWN
    val healthSummary = when (healthStatus) {
        VpnState.ConnectivityStatus.HEALTHY -> state.vpn.detail ?: "Прокси доступен"
        VpnState.ConnectivityStatus.INTERNET_UNAVAILABLE -> "Нет доступа к интернету через прокси"
        VpnState.ConnectivityStatus.PROXY_UNREACHABLE -> "Интернет есть · прокси не отвечает"
        VpnState.ConnectivityStatus.UNKNOWN -> null
    }
    val selected = state.nodes.firstOrNull { it.tag == state.selectedTag }
    val egressTitle = when {
        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_DIRECT -> "Tor / Arti · direct"
        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.PROXY_TO_TOR -> "Proxy → Tor"
        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_TO_PROXY -> "Tor → ${selected?.tag ?: "Proxy"}"
        else -> selected?.tag ?: "Узел не выбран"
    }
    val egressSubtitle = when {
        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_DIRECT -> "Трафик приложений выходит через Tor"
        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.PROXY_TO_TOR -> "Arti использует выбранный proxy как underlay"
        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_TO_PROXY -> "Подключение к proxy через Tor"
        else -> selected?.let { "${it.protocol.uppercase()} · ${it.address}:${it.port ?: "?"}" } ?: "Импортируй профиль или подписку"
    }

    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Card(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(24.dp),
            colors = CardDefaults.cardColors(containerColor = Panel),
            border = BorderStroke(1.dp, if (connected) Color(0xFF42604A) else Border),
        ) {
            Column(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 18.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text("СОЕДИНЕНИЕ", color = Muted, fontSize = 10.sp, letterSpacing = 1.2.sp)
                        Text("Защищённое подключение", color = TextPrimary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    }
                    StatusPill(
                        when {
                            connected -> "ЗАЩИЩЕНО"
                            healthFailed -> "НЕТ ДОСТУПА"
                            connecting || verifying -> "ПРОВЕРКА"
                            else -> "ОТКЛЮЧЕНО"
                        },
                        connected,
                        warning = healthFailed,
                    )
                }
                Spacer(Modifier.height(17.dp))
                Box(
                    modifier = Modifier.size(112.dp).clip(CircleShape)
                        .background(if (connected) Color(0xFF1B3026) else Color(0xFF182528))
                        .clickable(enabled = !connecting && !state.isTestingLatency && (coreActive || state.nodes.isNotEmpty() || cleanupRetryRequired), onClick = onConnect),
                    contentAlignment = Alignment.Center,
                ) {
                    if (connecting) {
                        CircularProgressIndicator(color = Cyan, strokeWidth = 2.5.dp, modifier = Modifier.size(45.dp))
                    } else {
                        ConnectionGlyph(active = connected)
                    }
                }
                Spacer(Modifier.height(13.dp))
                Text(
                    when (state.vpn.status) {
                        VpnState.Status.CONNECTED -> when {
                            connected -> "Защищённое соединение активно"
                            healthFailed -> "Прокси недоступен"
                            else -> "Проверяем соединение"
                        }
                        VpnState.Status.STARTING -> "Подключаемся"
                        VpnState.Status.STOPPING -> "Отключаемся"
                        VpnState.Status.ERROR -> "Ошибка соединения"
                        else -> "Вы не подключены"
                    },
                    color = if (connected) Acid else TextPrimary,
                    fontSize = 18.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    healthSummary ?: if (coreActive) "Туннель активен · проверяем внешний доступ" else state.vpn.detail ?: "Трафик пока не проходит через туннель",
                    color = if (healthFailed) Color(0xFFFF9999) else Muted,
                    fontSize = 11.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                state.vpn.probeLatencyMs?.let {
                    Text("Проверка egress · ${it} ms", color = if (connected) Acid else Muted, fontSize = 10.sp, modifier = Modifier.padding(top = 5.dp))
                }
                Spacer(Modifier.height(16.dp))
                val currentOnConnect by rememberUpdatedState(onConnect)
                val currentOnEmergencyReset by rememberUpdatedState(onEmergencyReset)
                val connectEnabled = !connecting && !state.isTestingLatency && (coreActive || state.nodes.isNotEmpty() || cleanupRetryRequired)
                val currentConnectEnabled by rememberUpdatedState(connectEnabled)
                val resetGestureEnabled = !state.isTestingLatency
                Surface(
                    modifier = Modifier.fillMaxWidth().height(48.dp).pointerInput(resetGestureEnabled) {
                        // A normal tap is disabled while STARTING/STOPPING, but the
                        // five-second emergency hold must remain available to recover it.
                        if (resetGestureEnabled) {
                            awaitEachGesture {
                                awaitFirstDown()
                                var released = false
                                var cancelled = false
                                val finished = withTimeoutOrNull(5_000L) {
                                    val up = waitForUpOrCancellation()
                                    released = up != null
                                    cancelled = up == null
                                    true
                                } ?: false
                                when {
                                    finished && released && currentConnectEnabled -> currentOnConnect()
                                    !finished && !cancelled -> currentOnEmergencyReset()
                                }
                            }
                        }
                    },
                    shape = RoundedCornerShape(14.dp),
                    color = if (connectEnabled) Acid else Color(0xFF394139),
                ) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Text(
                            when {
                                cleanupRetryRequired -> "ПОВТОРИТЬ ОСТАНОВКУ"
                                coreActive -> "ОТКЛЮЧИТЬ"
                                else -> "ПОДКЛЮЧИТЬ"
                            },
                            color = if (connectEnabled) Color(0xFF11170C) else Muted,
                            fontWeight = FontWeight.Bold,
                            letterSpacing = 1.1.sp,
                        )
                    }
                }
                Text(
                    "Удерживай 5 секунд — аварийный сброс Xray, Arti и VPN-сессии.",
                    color = Muted,
                    fontSize = 9.sp,
                    lineHeight = 12.sp,
                    modifier = Modifier.padding(top = 5.dp),
                )
                Spacer(Modifier.height(9.dp))
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        SectionLabel("КАК ВЫБИРАЕТСЯ СЕРВЕР")
                        Text(state.observatoryMode.title, color = TextPrimary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                        Text(state.observatoryMode.description, color = Muted, fontSize = 10.sp, lineHeight = 13.sp)
                    }
                    OutlinedButton(onClick = { showConnectionModes = !showConnectionModes }, enabled = !state.isTestingLatency) { Text(if (showConnectionModes) "Свернуть" else "Изменить", color = Cyan, fontSize = 10.sp) }
                }
                if (showConnectionModes) {
                    ObservatoryModeSelector(state.observatoryMode, onModeChange, enabled = !state.isTestingLatency)
                    Text("Проверка альтернативных серверов и Smart Select выполняются до запуска VPN. Активный туннель не прерывается ради теста.", color = Muted, fontSize = 9.sp, lineHeight = 12.sp)
                }
                if (coreActive) Text("Новый режим применяется при следующем подключении.", color = Cyan, fontSize = 9.sp, lineHeight = 12.sp)
                if (state.isTestingLatency) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text("OBSERVATORY · ${state.probeProgress}/${state.probeTotal}", color = Cyan, fontSize = 9.sp, letterSpacing = .8.sp)
                        CircularProgressIndicator(modifier = Modifier.size(15.dp), strokeWidth = 2.dp, color = Cyan)
                    }
                }
            }
        }

        FeatureCard {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    SectionLabel("ТЕКУЩИЙ МАРШРУТ")
                    Text(egressTitle, color = TextPrimary, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(egressSubtitle, color = Muted, fontSize = 11.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                Surface(shape = RoundedCornerShape(12.dp), color = Color(0xFF1D3034)) {
                    Text("↗", color = Cyan, fontSize = 20.sp, modifier = Modifier.padding(horizontal = 13.dp, vertical = 9.dp))
                }
            }
            if (state.chainTags.size > 1) {
                Text("${state.chainTags.size} HOPS IN CHAIN", color = Cyan, fontSize = 9.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.sp)
            }
            OutlinedButton(onClick = onConnections, contentPadding = PaddingValues(0.dp)) {
                Text("Управление серверами и профилями  →", color = Cyan, fontSize = 11.sp)
            }
        }

        FeatureCard {
            SectionLabel("БЫСТРЫЕ НАСТРОЙКИ")
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                listOf("Маршрут" to onRouting, "Цепочка" to onChain, "Защита" to onSecurity).forEach { (label, action) ->
                    Surface(
                        modifier = Modifier.weight(1f).clickable(onClick = action),
                        color = PanelRaised,
                        shape = RoundedCornerShape(11.dp),
                        border = BorderStroke(1.dp, Border),
                    ) {
                        Text(label, color = TextPrimary, fontSize = 10.sp, fontWeight = FontWeight.Medium, modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    }
                }
            }
        }
        if (coreActive) {
            FeatureCard {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    SectionLabel("ТЕКУЩИЙ ТРАФИК")
                    Text("Xray · 2 сек", color = Muted, fontSize = 9.sp)
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    TrafficMetric("DOWNLOAD", formatSpeed(state.trafficDownloadBytesPerSecond) + "/s", Cyan, Modifier.weight(1f))
                    TrafficMetric("UPLOAD", formatSpeed(state.trafficUploadBytesPerSecond) + "/s", Acid, Modifier.weight(1f))
                }
                Text("За сессию  ↓ ${formatBytes(state.trafficDownloadBytes)}   ↑ ${formatBytes(state.trafficUploadBytes)}", color = Muted, fontSize = 10.sp)
            }
        }

        state.metadata?.let { metadata ->
            FeatureCard {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        SectionLabel("ПОДПИСКА")
                        Text(metadata.title ?: "Текущая подписка", color = TextPrimary, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(state.lastRefreshAt?.let { "Обновлено ${SimpleDateFormat("dd.MM HH:mm", Locale.getDefault()).format(Date(it))}" } ?: "Данные сервера", color = Muted, fontSize = 9.sp)
                    }
                    OutlinedButton(onClick = onRefresh, enabled = !state.isImporting) {
                        Text(if (state.isImporting) "…" else "↻", color = Cyan, fontSize = 18.sp)
                    }
                }
                val total = metadata.totalBytes
                val usage = when {
                    total == null -> "${formatBytes(metadata.usedBytes)} использовано"
                    total == 0L -> "${formatBytes(metadata.usedBytes)} · безлимит"
                    else -> "${formatBytes(metadata.usedBytes)} из ${formatBytes(total)}"
                }
                Text(usage, color = TextPrimary, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                if (total != null && total > 0L) {
                    val fraction = (metadata.usedBytes.toDouble() / total.toDouble()).toFloat().coerceIn(0f, 1f)
                    androidx.compose.material3.LinearProgressIndicator(
                        progress = { fraction },
                        modifier = Modifier.fillMaxWidth().height(6.dp).clip(CircleShape),
                        color = Acid,
                        trackColor = Border,
                    )
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text("↑ ${formatBytes(metadata.uploadBytes ?: 0L)}", color = Muted, fontSize = 10.sp)
                    Text("↓ ${formatBytes(metadata.downloadBytes ?: 0L)}", color = Muted, fontSize = 10.sp)
                }
                metadata.expiresAtEpochSeconds?.let { Text("Действует до ${formatDateTime(it)}", color = Muted, fontSize = 10.sp) }
                metadata.refillAtEpochSeconds?.let { Text("Обновление трафика ${formatDateTime(it)}", color = Muted, fontSize = 10.sp) }
                metadata.updateIntervalHours?.let { Text("Интервал обновления: ${it} ч", color = Muted, fontSize = 10.sp) }
                when {
                    metadata.hwidLimitReached -> Text("Лимит устройств исчерпан", color = Color(0xFFFF9999), fontSize = 10.sp)
                    metadata.hwidActive && metadata.hwidLimit -> Text("HWID-защита активна · лимит устройств включён", color = Muted, fontSize = 10.sp)
                    metadata.hwidActive -> Text("HWID-защита активна", color = Muted, fontSize = 10.sp)
                    metadata.hwidNotSupported -> Text("Сервер не поддерживает HWID для этого клиента", color = Muted, fontSize = 10.sp)
                }
                metadata.supportUrl?.let { url ->
                    OutlinedButton(onClick = { runCatching { uriHandler.openUri(url) } }, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 3.dp)) { Text("Поддержка ↗", color = Cyan, fontSize = 11.sp) }
                }
                metadata.webPageUrl?.let { url ->
                    OutlinedButton(onClick = { runCatching { uriHandler.openUri(url) } }, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 3.dp)) { Text("Страница подписки ↗", color = Cyan, fontSize = 11.sp) }
                }
                metadata.announce?.takeIf { it.isNotBlank() }?.let {
                    Text(it.take(240), color = Cyan, fontSize = 11.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
            }
        }

        if (state.nodes.isEmpty()) {
            FeatureCard {
                SectionLabel("НАЧАЛО РАБОТЫ")
                Text("Добавь первое подключение", color = TextPrimary, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                Text("Импортируй подписку или ссылку конфигурации — после этого можно будет запустить защищённое соединение.", color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
                Button(
                    onClick = onImport,
                    modifier = Modifier.fillMaxWidth().height(44.dp),
                    shape = RoundedCornerShape(13.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = Acid, contentColor = Color(0xFF11170C)),
                ) { Text("ИМПОРТИРОВАТЬ", fontWeight = FontWeight.Bold, letterSpacing = .8.sp) }
            }
        }
    }
}

@Composable
private fun TrafficMetric(label: String, value: String, color: Color, modifier: Modifier = Modifier) {
    Surface(modifier = modifier, color = PanelRaised, shape = RoundedCornerShape(14.dp)) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 13.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(label, color = Muted, fontSize = 9.sp, letterSpacing = 1.sp)
            Text(value, color = color, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun ObservatoryModeSelector(selected: ObservatoryMode, onSelect: (ObservatoryMode) -> Unit, enabled: Boolean) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        ObservatoryMode.entries.forEach { mode ->
            Surface(
                modifier = Modifier.weight(1f).clickable(enabled = enabled) { onSelect(mode) },
                shape = RoundedCornerShape(10.dp),
                color = if (selected == mode) Color(0xFF254044) else PanelRaised,
                border = BorderStroke(1.dp, if (selected == mode) Cyan.copy(alpha = .7f) else Border),
            ) {
                Text(
                    mode.title,
                    color = if (selected == mode) Cyan else if (enabled) Muted else Muted.copy(alpha = .55f),
                    fontSize = 9.sp,
                    fontWeight = if (selected == mode) FontWeight.Bold else FontWeight.Medium,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    maxLines = 1,
                    modifier = Modifier.padding(horizontal = 3.dp, vertical = 10.dp),
                )
            }
        }
    }
}

@Composable
private fun ObservatoryScreen(
    state: MainUiState,
    onTestSelected: () -> Unit,
    onTestAll: () -> Unit,
    onConnections: () -> Unit,
) {
    val selected = state.nodes.firstOrNull { it.tag == state.selectedTag }
    val vpnStopped = state.vpn.status == VpnState.Status.DISCONNECTED
    val groupId = state.selectedGroupId ?: "local"
    val results = state.probeResults.values
        .filter { it.groupId == groupId }
        .sortedWith(
            when (state.observatoryMode) {
                ObservatoryMode.STABILITY -> compareBy<NodeProbeResult> { !it.isReachable }
                    .thenBy { it.packetLossPercent }
                    .thenBy { it.jitterMs ?: Long.MAX_VALUE }
                    .thenBy { it.medianLatencyMs ?: Long.MAX_VALUE }
                ObservatoryMode.AUTO, ObservatoryMode.LESS_PING, ObservatoryMode.MANUAL ->
                    compareBy<NodeProbeResult> { !it.isReachable }
                        .thenBy { it.medianLatencyMs ?: Long.MAX_VALUE }
                        .thenBy { it.packetLossPercent }
            },
        )
    val best = results.mapNotNull { it.medianLatencyMs }.minOrNull()
    val jitterValues = results.mapNotNull { it.jitterMs }
    val averageJitter = jitterValues.takeIf { it.isNotEmpty() }?.average()?.toLong()
    val lossValues = results.map { it.packetLossPercent }
    val averageLoss = lossValues.takeIf { it.isNotEmpty() }?.average()?.toInt()

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        ScreenTitle("Проверка соединения", "Доступность серверов и качество маршрута")
        Card(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(22.dp),
            colors = CardDefaults.cardColors(containerColor = Panel),
            border = BorderStroke(1.dp, Border),
        ) {
            Column(Modifier.fillMaxWidth().padding(17.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        SectionLabel("ПРОВЕРКА СОЕДИНЕНИЯ")
                        Text("Контроль качества соединения", color = TextPrimary, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    }
                    StatusPill(if (state.isTestingLatency) "SCANNING" else "READY", state.isTestingLatency)
                }
                Text(
                    "Метод: ${state.pingMethod.title} · режим: ${state.observatoryMode.title}",
                    color = Cyan,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                    MetricChip("NODES", state.nodes.size.toString(), Modifier.weight(1f))
                    MetricChip("ONLINE", "${results.count { it.isReachable }}/${results.size}", Modifier.weight(1f))
                    MetricChip("BEST RTT", best?.let { "$it ms" } ?: "—", Modifier.weight(1f))
                    MetricChip("LOSS", averageLoss?.let { "$it%" } ?: "—", Modifier.weight(1f))
                }
                if (averageJitter != null || state.lastProbeAt != null) {
                    Text(
                        "AVG JITTER · ${averageJitter?.let { "$it ms" } ?: "—"}" +
                            state.lastProbeAt?.let { "  ·  LAST SCAN ${SimpleDateFormat("HH:mm:ss", Locale.getDefault()).format(Date(it))}" }.orEmpty(),
                        color = Muted, fontSize = 9.sp,
                    )
                }
                if (state.isTestingLatency) {
                    Text("Проверка ${state.probeProgress} из ${state.probeTotal}", color = Cyan, fontSize = 10.sp)
                } else {
                    state.lastProbeSummary?.let { Text(it, color = Muted, fontSize = 10.sp, lineHeight = 14.sp) }
                }
                if (state.vpn.isConnected) {
                    Text(
                        "ACTIVE TUNNEL · ${state.vpn.probeLatencyMs?.let { "$it ms" } ?: "ожидание проверки"} · ${state.vpn.connectivityStatus.name}",
                        color = if (state.vpn.connectivityStatus == VpnState.ConnectivityStatus.HEALTHY) Acid else Muted,
                        fontSize = 10.sp,
                    )
                }
            }
        }

        FeatureCard {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                SectionLabel("ПРОВЕРКА СЕРВЕРА")
                StatusPill(if (state.isTestingLatency) "TESTING" else state.pingMethod.name, state.isTestingLatency)
            }
            if (selected == null) {
                Text("Узел не выбран", color = TextPrimary, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                Text("Сначала импортируй профиль и выбери конфигурацию.", color = Muted, fontSize = 11.sp)
                OutlinedButton(onClick = onConnections, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(13.dp)) {
                    Text("Открыть подключения", color = Cyan)
                }
            } else {
                val result = state.probeResults[nodeProbeKey(groupId, selected.tag)]
                Text(selected.tag, color = TextPrimary, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                Text("${selected.protocol.uppercase()} · ${selected.address}:${selected.port ?: "?"}", color = Muted, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                result?.let {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        MetricChip("MEDIAN", it.medianLatencyMs?.let { ms -> "$ms ms" } ?: "—", Modifier.weight(1f))
                        MetricChip("JITTER", it.jitterMs?.let { ms -> "$ms ms" } ?: "—", Modifier.weight(1f))
                        MetricChip("LOSS", "${it.packetLossPercent}%", Modifier.weight(1f))
                    }
                    Text("${it.successSamples}/${it.totalSamples} успешных · ${it.method.title}", color = Muted, fontSize = 10.sp)
                    when {
                        it.connectionProfile != null -> Text("Найден рабочий профиль ${it.connectionProfile.fingerprint ?: "TLS"}${if (it.connectionProfile.fragmentEnabled == true) " + Fragment" else ""}. Проверено вариантов: ${it.recoveryCandidatesTried}. Сохранён для следующего подключения.", color = Acid, fontSize = 10.sp, lineHeight = 13.sp)
                        it.recoveryAttempted -> Text("Автоподбор запускался: проверено ${it.recoveryCandidatesTried} вариантов. Подходящий профиль не найден.", color = Color(0xFFFFC078), fontSize = 10.sp, lineHeight = 13.sp)
                        it.isReachable -> Text("Исходный профиль отвечает — дополнительный подбор не понадобился.", color = Muted, fontSize = 10.sp)
                        else -> Text("Автоподбор работает для HTTP GET/HEAD и TLS/REALITY TCP. Другие методы проверяют только исходный профиль.", color = Muted, fontSize = 10.sp, lineHeight = 13.sp)
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = onTestSelected,
                        enabled = vpnStopped && !state.isTestingLatency,
                        modifier = Modifier.weight(1f).height(44.dp),
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = Acid, contentColor = Color(0xFF11170C), disabledContainerColor = Color(0xFF394139)),
                    ) {
                        if (state.probingNodeKeys.contains(nodeProbeKey(groupId, selected.tag))) CircularProgressIndicator(modifier = Modifier.size(15.dp), strokeWidth = 2.dp, color = Color(0xFF11170C))
                        else Text("ПРОВЕРИТЬ ВЫБРАННЫЙ", fontWeight = FontWeight.Bold, fontSize = 10.sp)
                    }
                    OutlinedButton(
                        onClick = onTestAll,
                        enabled = vpnStopped && !state.isTestingLatency && state.nodes.isNotEmpty(),
                        modifier = Modifier.weight(1f).height(44.dp),
                        shape = RoundedCornerShape(12.dp),
                    ) { Text("ПРОВЕРИТЬ ВСЕ", color = Cyan, fontSize = 10.sp, fontWeight = FontWeight.Bold) }
                }
                if (!vpnStopped) Text("Проверка кандидатов доступна до запуска VPN. Активный Xray instance не допускает параллельный probe engine.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
            }
        }

        FeatureCard {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    SectionLabel("АВТОМАТИЧЕСКИЙ ВЫБОР")
                    Text("Автоматический выбор маршрута", color = TextPrimary, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                }
                StatusPill(if (state.observatoryMode == ObservatoryMode.MANUAL) "ВРУЧНУЮ" else "АВТО", state.observatoryMode != ObservatoryMode.MANUAL)
            }
            Text(state.observatoryMode.description, color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
            Text(
                "Перед подключением приложение проверяет серверы. Если совместимый TLS/REALITY TCP узел не отвечает на HTTP-проверку, Observatory пробует ограниченный набор fingerprint и Fragment. Успешный вариант сохраняется отдельно для узла. Mux не участвует в подборе handshake.",
                color = Muted,
                fontSize = 10.sp,
                lineHeight = 14.sp,
            )
            if (results.isNotEmpty()) {
                androidx.compose.material3.HorizontalDivider(color = Border)
                Text("РЕЗУЛЬТАТЫ ПРОВЕРКИ", color = Muted, fontSize = 9.sp, letterSpacing = 1.2.sp)
                results.take(12).forEachIndexed { index, result ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("${index + 1}", color = Cyan, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(result.nodeTag, color = TextPrimary, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text("${result.successSamples}/${result.totalSamples} · jitter ${result.jitterMs?.let { "$it ms" } ?: "—"} · loss ${result.packetLossPercent}%", color = Muted, fontSize = 9.sp)
                        }
                        Text(result.medianLatencyMs?.let { "$it ms" } ?: "FAIL", color = if (result.isReachable) Acid else Color(0xFFFF9999), fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            } else {
                Text("Пока нет результатов. Запусти PING ALL или выбери Auto / Less Ping / Stability на главном экране.", color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
            }
            OutlinedButton(onClick = onConnections, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(13.dp)) {
                Text("Открыть профили и узлы", color = Cyan)
            }
        }
    }
}

@Composable
private fun SettingsHubScreen(onSelect: (Int) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    val entries = listOf(
        Triple("Маршрутизация", "Приложения, DNS, фильтры и правила", 0),
        Triple("Chain Studio", "Proxy hops и топология Tor", 1),
        Triple("Проверки сети", "Метод проверки, задержка и доступность", 4),
        Triple("Диагностика", "Состояние VPN, Xray, сети и событий", 2),
        Triple("Защита и приватность", "Guard, Panic Wipe и локальные секреты", 3),
        Triple("Логи и Logcat", "Журналы приложения и подключений", 5),
        Triple("Внешний вид", "Тема, цвет акцента и читаемость", 6),
        Triple("Открытые лицензии", "Лицензии компонентов и notices", 7),
    )
    val filtered = entries.filter { query.isBlank() || it.first.contains(query, true) || it.second.contains(query, true) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        ScreenTitle("Ещё", "Инструменты и расширенные настройки")
        OutlinedTextField(value = query, onValueChange = { query = it }, modifier = Modifier.fillMaxWidth(), singleLine = true, label = { Text("Найти настройку") }, placeholder = { Text("Например: DNS, Tor, журналы") })
        if (filtered.isEmpty()) {
            Text("Не найдено. Попробуй другое название или ключевое слово.", color = Muted, fontSize = 11.sp)
        } else {
            Text("СЕТЬ И СОЕДИНЕНИЕ", color = Muted, fontSize = 9.sp, letterSpacing = 1.2.sp)
            filtered.filter { it.third in setOf(0, 1, 4) }.forEach { (title, description, index) -> SettingsEntry(title, description, String.format(Locale.ROOT, "%02d", index + 1)) { onSelect(index) } }
            Text("СИСТЕМА И ПРИВАТНОСТЬ", color = Muted, fontSize = 9.sp, letterSpacing = 1.2.sp)
            filtered.filter { it.third in setOf(2, 3, 5, 6, 7) }.forEach { (title, description, index) -> SettingsEntry(title, description, String.format(Locale.ROOT, "%02d", index + 1)) { onSelect(index) } }
        }
        FeatureCard {
            SectionLabel("DROP//OFF")
            Text("Расширенные настройки — по необходимости", color = TextPrimary, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            Text("Основные действия остаются на главных экранах. Расширенные настройки сгруппированы по задачам и доступны через поиск.", color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
        }
    }
}

@Composable
private fun OpenSourceLicensesScreen() {
    val context = LocalContext.current
    var dialogTitle by remember { mutableStateOf<String?>(null) }
    var dialogContent by remember { mutableStateOf("") }
    val entries = listOf(
        Triple("DROP//OFF Mobile", "Apache-2.0 · first-party source", "licenses/DROP-OFF-LICENSE-Apache-2.0.txt"),
        Triple("libXray wrapper", "MIT · native wrapper", "licenses/third-party/libXray-MIT.txt"),
        Triple("Xray-core", "MPL-2.0 · pinned upstream component", "licenses/third-party/Xray-core-MPL-2.0.txt"),
        Triple("Arti", "Apache-2.0 · Tor runtime", "licenses/third-party/arti-2.9.0/LICENSE-APACHE"),
        Triple("Lyrebird", "BSD-2-Clause / BSD-3-Clause · pluggable transports", "licenses/third-party/lyrebird-0.10.1/LICENSE"),
        Triple("Third-party notices", "Component inventory and current license status", "licenses/THIRD_PARTY_NOTICES.md"),
    )
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        ScreenTitle("Открытые лицензии", "Open-source components · licenses · notices")
        Text(
            "Лицензия DROP//OFF распространяется только на first-party код. Сторонние компоненты сохраняют собственные лицензии.",
            color = Muted, fontSize = 11.sp, lineHeight = 15.sp,
        )
        entries.forEachIndexed { index, entry ->
            SettingsEntry(entry.first, entry.second, String.format(Locale.ROOT, "%02d", index + 1)) {
                dialogTitle = entry.first
                dialogContent = runCatching {
                    context.assets.open(entry.third).bufferedReader(Charsets.UTF_8).use { it.readText() }
                }.getOrElse {
                    "Текст лицензии пока не включён в assets этой сборки. Публичный бинарный релиз должен быть заблокирован до добавления полного license bundle."
                }
            }
        }
        FeatureCard {
            SectionLabel("RELEASE READINESS")
            Text("Инвентаризация зависимостей ещё не завершена.", color = TextPrimary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            Text(
                "Полные upstream license texts Arti и Lyrebird, транзитивные Rust/Go inventories и проверка LGPL/BSD зависимостей остаются обязательными до публичного Release.",
                color = Muted, fontSize = 10.sp, lineHeight = 14.sp,
            )
        }
    }
    dialogTitle?.let { title ->
        AlertDialog(
            onDismissRequest = { dialogTitle = null },
            containerColor = Panel,
            title = { Text(title, color = TextPrimary, fontSize = 15.sp) },
            text = {
                Column(Modifier.height(420.dp).verticalScroll(rememberScrollState())) {
                    Text(dialogContent, color = Muted, fontSize = 9.sp, lineHeight = 13.sp)
                }
            },
            confirmButton = {
                OutlinedButton(onClick = { dialogTitle = null }) { Text("Закрыть", color = Acid) }
            },
        )
    }
}

@Composable
private fun AppearanceScreen() {
    val context = LocalContext.current
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        ScreenTitle("Внешний вид", "Настрой интерфейс под освещение и комфорт")
        FeatureCard {
            Text("Тема приложения", color = TextPrimary, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            listOf(false to "Тёмная", true to "Светлая").forEach { (light, label) ->
                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable { saveAppearance(context, light = light) }.padding(vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = lightThemeState.value == light, onClick = { saveAppearance(context, light = light) })
                    Text(label, color = TextPrimary, fontSize = 14.sp)
                }
            }
        }
        FeatureCard {
            Text("Цвет акцента", color = TextPrimary, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            listOf("sage" to "Шалфей", "blue" to "Холодный синий", "amber" to "Тёплый янтарный").forEach { (accent, label) ->
                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable { saveAppearance(context, accent = accent) }.padding(vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(selected = accentThemeState.value == accent, onClick = { saveAppearance(context, accent = accent) })
                    Text(label, color = TextPrimary, fontSize = 14.sp)
                    Spacer(Modifier.weight(1f))
                    Box(Modifier.size(20.dp).clip(CircleShape).background(when (accent) {
                        "blue" -> if (lightThemeState.value) Color(0xFF416F91) else Color(0xFF8CB9D8)
                        "amber" -> if (lightThemeState.value) Color(0xFF8A6A32) else Color(0xFFD4B477)
                        else -> if (lightThemeState.value) Color(0xFF587B5D) else Color(0xFFA8C69A)
                    }))
                }
            }
        }
        Text("Изменения применяются сразу и сохраняются на устройстве.", color = Muted, fontSize = 12.sp)
    }
}

@Composable
private fun ObservatorySettingsScreen(state: MainUiState, viewModel: MainViewModel) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(11.dp)) {
        ScreenTitle("Проверки сети", "Выбери способ проверки доступности сервера")
        FeatureCard {
            SectionLabel("СПОСОБ ПРОВЕРКИ")
            Text("Выбери тип запроса, который будет использовать Observatory.", color = TextPrimary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            PingMethod.entries.forEach { method ->
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable(enabled = !state.isTestingLatency) { viewModel.setPingMethod(method) }.padding(vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    RadioButton(selected = state.pingMethod == method, onClick = { viewModel.setPingMethod(method) }, enabled = !state.isTestingLatency)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                            Text(method.title, color = TextPrimary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                            Text(method.scope, color = Cyan, fontSize = 9.sp, letterSpacing = .7.sp)
                        }
                        Text(method.subtitle, color = Muted, fontSize = 10.sp, lineHeight = 13.sp)
                    }
                }
            }
        }
        FeatureCard {
            SectionLabel("КАК РАБОТАЕТ ПРОВЕРКА")
            Text("HTTP и TCP-проверки выполняются через проверяемый сервер. ICMP проверяет доступность IP-адреса напрямую и может фильтроваться сетью.", color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
            Text("ICMP Echo выполняется системным механизмом Android к адресу самого сервера и не проходит через proxy. Некоторые провайдеры и серверы фильтруют ICMP; отсутствие ответа не доказывает недоступность proxy.", color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
            Text("Проверка серверов доступна при отключённом VPN. Останови соединение, чтобы запустить проверку.", color = Acid, fontSize = 10.sp, lineHeight = 14.sp)
        }
    }
}

@Composable
private fun SettingsEntry(title: String, description: String, number: String, onClick: () -> Unit) {
    Card(
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick),
        shape = RoundedCornerShape(17.dp),
        colors = CardDefaults.cardColors(containerColor = Panel),
        border = BorderStroke(1.dp, Border),
    ) {
        Row(Modifier.fillMaxWidth().padding(15.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Surface(shape = RoundedCornerShape(11.dp), color = PanelRaised) {
                Text(number, color = Cyan, fontSize = 11.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 11.dp, vertical = 10.dp))
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(title, color = TextPrimary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                Text(description, color = Muted, fontSize = 10.sp, lineHeight = 13.sp)
            }
            Text("›", color = Cyan, fontSize = 23.sp)
        }
    }
}

@Composable
private fun ConnectionGlyph(active: Boolean) {
    val tint = if (active) Acid else Cyan
    Canvas(Modifier.size(58.dp)) {
        val stroke = Stroke(width = 5.dp.toPx(), cap = StrokeCap.Round)
        val inset = 7.dp.toPx()
        drawArc(color = tint, startAngle = 42f, sweepAngle = 276f, useCenter = false,
            topLeft = androidx.compose.ui.geometry.Offset(inset, inset),
            size = androidx.compose.ui.geometry.Size(size.width - inset * 2, size.height - inset * 2), style = stroke)
        drawLine(color = tint, start = androidx.compose.ui.geometry.Offset(size.width / 2, 5.dp.toPx()),
            end = androidx.compose.ui.geometry.Offset(size.width / 2, size.height / 2), strokeWidth = 5.dp.toPx(), cap = StrokeCap.Round)
    }
}

@Composable
private fun NodesScreen(state: MainUiState, viewModel: MainViewModel, onImport: () -> Unit) {
    var section by rememberSaveable { mutableIntStateOf(0) }
    var expandedGroupId by rememberSaveable { mutableStateOf<String?>(null) }
    var editingGroupId by rememberSaveable { mutableStateOf<String?>(null) }
    var editedUrl by rememberSaveable { mutableStateOf("") }
    var pendingDeleteGroupId by rememberSaveable { mutableStateOf<String?>(null) }
    var pendingDeleteNodeTag by rememberSaveable { mutableStateOf<String?>(null) }
    var tuningNodeTag by rememberSaveable { mutableStateOf<String?>(null) }
    var nodeSearch by rememberSaveable { mutableStateOf("") }
    val selectedGroup = state.subscriptionGroups.firstOrNull { it.id == state.selectedGroupId }

    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(11.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text("Подключения", color = TextPrimary, fontSize = 21.sp, fontWeight = FontWeight.SemiBold)
                Text("Профили, серверы и параметры соединения", color = Muted, fontSize = 10.sp)
            }
            Button(
                onClick = onImport,
                shape = RoundedCornerShape(12.dp),
                contentPadding = PaddingValues(horizontal = 13.dp, vertical = 9.dp),
                colors = ButtonDefaults.buttonColors(containerColor = PanelRaised, contentColor = Cyan),
            ) { Text("＋  Импорт", fontSize = 11.sp, fontWeight = FontWeight.SemiBold) }
        }
        Surface(color = Panel, shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, Border)) {
            Row(Modifier.fillMaxWidth().padding(4.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                listOf("Профили · ${state.subscriptionGroups.size}", "Узлы · ${state.nodes.size}").forEachIndexed { index, label ->
                    Surface(
                        modifier = Modifier.weight(1f).clickable { section = index },
                        color = if (section == index) PanelRaised else Color.Transparent,
                        shape = RoundedCornerShape(10.dp),
                    ) {
                        Text(
                            label,
                            color = if (section == index) TextPrimary else Muted,
                            fontSize = 11.sp,
                            fontWeight = if (section == index) FontWeight.SemiBold else FontWeight.Normal,
                            modifier = Modifier.padding(vertical = 11.dp),
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                        )
                    }
                }
            }
        }

        if (section == 0) {
            LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (state.subscriptionGroups.isNotEmpty()) {
                    item {
                        Button(
                            onClick = viewModel::testAllProfiles,
                            enabled = !state.isTestingLatency && (state.vpn.status == VpnState.Status.DISCONNECTED),
                            modifier = Modifier.fillMaxWidth().height(40.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF254044), contentColor = Cyan),
                        ) {
                            Text(
                                if (state.isTestingLatency) "PING ${state.probeProgress}/${state.probeTotal}" else "PING ALL PROFILES",
                                fontSize = 10.sp, fontWeight = FontWeight.Bold,
                            )
                        }
                        Text("Один проход по всем профилям. Результаты сохраняются отдельно для каждого профиля и узла.", color = Muted, fontSize = 9.sp, lineHeight = 12.sp)
                        Text("SUBSCRIPTION SOURCES", color = Muted, fontSize = 9.sp, letterSpacing = 1.4.sp)
                    }
                    items(state.subscriptionGroups, key = { "group-${it.id}" }) { group ->
                        val selected = state.selectedGroupId == group.id
                        Card(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(17.dp),
                            colors = CardDefaults.cardColors(containerColor = if (selected) Color(0xFF18272A) else Panel),
                            border = BorderStroke(1.dp, if (selected) Color(0xFF3B7476) else Border),
                        ) {
                            Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
                                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Surface(shape = RoundedCornerShape(11.dp), color = Color(0xFF203337)) {
                                        Text("↗", color = Cyan, fontSize = 17.sp, modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp))
                                    }
                                    Column(Modifier.weight(1f).clickable { viewModel.selectSubscriptionGroup(group.id) }, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                        Text(group.name, color = TextPrimary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        Text(
                                            "${group.nodes.size} узлов · ${if (group.updatedAt > 0) SimpleDateFormat("dd.MM · HH:mm", Locale.getDefault()).format(Date(group.updatedAt)) else "ещё не обновлялась"}",
                                            color = Muted,
                                            fontSize = 10.sp,
                                        )
                                    }
                                    StatusPill(if (selected) "ACTIVE" else if (group.url.startsWith("local://")) "LOCAL" else "PROFILE", selected)
                                }
                                val total = group.metadata.totalBytes
                                val quota = when {
                                    total == 0L -> "${formatBytes(group.metadata.usedBytes)} · безлимит"
                                    total != null -> "${formatBytes(group.metadata.usedBytes)} из ${formatBytes(total)}"
                                    else -> "Трафик не передан сервером"
                                }
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                    Text(quota, color = TextPrimary, fontSize = 11.sp, fontWeight = FontWeight.Medium)
                                    group.metadata.expiresAtEpochSeconds?.let { Text("до ${formatDateTime(it)}", color = Muted, fontSize = 10.sp) }
                                }
                                val groupResults = group.nodes.mapNotNull { state.probeResults[nodeProbeKey(group.id, it.tag)] }
                                if (groupResults.isNotEmpty()) {
                                    val online = groupResults.count { it.isReachable }
                                    val best = groupResults.mapNotNull { it.medianLatencyMs }.minOrNull()
                                    Text("PING · $online/${group.nodes.size} online${best?.let { " · best ${it} ms" } ?: ""}", color = Cyan, fontSize = 10.sp)
                                }
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                                    Button(
                                        onClick = { viewModel.selectSubscriptionGroup(group.id); section = 1 },
                                        modifier = Modifier.weight(1f).height(38.dp),
                                        shape = RoundedCornerShape(11.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = if (selected) Color(0xFF263B3D) else PanelRaised, contentColor = if (selected) Cyan else TextPrimary),
                                        contentPadding = PaddingValues(horizontal = 8.dp),
                                    ) { Text(if (selected) "Открыть узлы" else "Выбрать", fontSize = 10.sp) }
                                    OutlinedButton(
                                        onClick = { viewModel.testSubscriptionGroup(group.id) },
                                        enabled = !state.isTestingLatency && (state.vpn.status == VpnState.Status.DISCONNECTED),
                                        modifier = Modifier.height(38.dp),
                                        shape = RoundedCornerShape(11.dp),
                                        contentPadding = PaddingValues(horizontal = 10.dp),
                                    ) { Text(if (state.probingNodeKeys.any { it.startsWith("${group.id}::") }) "…" else "PING", color = Cyan, fontSize = 9.sp, fontWeight = FontWeight.Bold) }
                                    if (!group.url.startsWith("local://")) {
                                        OutlinedButton(
                                            onClick = { viewModel.refreshSubscriptionGroup(group.id) },
                                            enabled = !state.isImporting,
                                            modifier = Modifier.height(38.dp),
                                            shape = RoundedCornerShape(11.dp),
                                            contentPadding = PaddingValues(horizontal = 13.dp),
                                        ) { Text(if (state.isImporting) "…" else "↻", color = Cyan, fontSize = 14.sp) }
                                    }
                                    OutlinedButton(
                                        onClick = { expandedGroupId = if (expandedGroupId == group.id) null else group.id },
                                        modifier = Modifier.height(38.dp),
                                        shape = RoundedCornerShape(11.dp),
                                        contentPadding = PaddingValues(horizontal = 14.dp),
                                    ) { Text("···", color = Muted, fontSize = 14.sp) }
                                }
                                if (expandedGroupId == group.id) {
                                    androidx.compose.material3.HorizontalDivider(color = Border)
                                    if (!group.url.startsWith("local://")) {
                                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                            OutlinedButton(onClick = { viewModel.copySubscriptionUrl(group.id) }, contentPadding = PaddingValues(0.dp)) { Text("Копировать URL", color = Cyan, fontSize = 10.sp) }
                                            OutlinedButton(onClick = { viewModel.shareSubscriptionLink(group.id) }, contentPadding = PaddingValues(0.dp)) { Text("Поделиться", color = Cyan, fontSize = 10.sp) }
                                            OutlinedButton(onClick = { viewModel.shareSubscriptionQr(group.id) }, contentPadding = PaddingValues(0.dp)) { Text("QR", color = Cyan, fontSize = 10.sp) }
                                        }
                                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                            OutlinedButton(onClick = { editingGroupId = group.id; editedUrl = group.url }, enabled = !state.isImporting, contentPadding = PaddingValues(0.dp)) { Text("Изменить URL", color = Muted, fontSize = 10.sp) }
                                            OutlinedButton(onClick = { pendingDeleteGroupId = group.id }, enabled = !state.isImporting, contentPadding = PaddingValues(0.dp)) { Text("Удалить", color = Color(0xFFFF8B8B), fontSize = 10.sp) }
                                        }
                                    } else {
                                        Text("Локальные share-ссылки · профиль не обновляется по URL.", color = Muted, fontSize = 10.sp)
                                        OutlinedButton(onClick = { pendingDeleteGroupId = group.id }, enabled = !state.isImporting, contentPadding = PaddingValues(0.dp)) { Text("Удалить локальный профиль", color = Color(0xFFFF8B8B), fontSize = 10.sp) }
                                    }
                                    if (!group.url.startsWith("local://") && group.excludedNodeTags.isNotEmpty()) {
                                        OutlinedButton(onClick = { viewModel.restoreDeletedNodes(group.id) }, enabled = !state.isImporting, contentPadding = PaddingValues(0.dp)) {
                                            Text("Восстановить скрытые узлы · ${group.excludedNodeTags.size}", color = Acid, fontSize = 10.sp)
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else {
                    item {
                        EmptyState("Нет профилей", "Импортируй HTTPS-подписку или одну либо несколько share-ссылок.", onImport)
                    }
                }
            }
        } else {
            LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(9.dp)) {
                item {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(selectedGroup?.name ?: "Все доступные узлы", color = TextPrimary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text("${state.nodes.size} конфигураций", color = Muted, fontSize = 10.sp)
                        }
                        if (state.subscriptionUrlSet) {
                            OutlinedButton(onClick = viewModel::refreshSubscription, enabled = !state.isImporting) {
                                Text(if (state.isImporting) "…" else "↻ Обновить", color = Cyan, fontSize = 10.sp)
                            }
                        }
                    }
                    if (state.nodes.isNotEmpty()) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(
                                onClick = viewModel::testAllCurrentNodes,
                                enabled = !state.isTestingLatency && (state.vpn.status == VpnState.Status.DISCONNECTED),
                                modifier = Modifier.weight(1f).height(40.dp),
                                shape = RoundedCornerShape(12.dp),
                                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF254044), contentColor = Cyan),
                            ) { Text(if (state.isTestingLatency) "PING ${state.probeProgress}/${state.probeTotal}" else "PING ALL NODES", fontSize = 10.sp, fontWeight = FontWeight.Bold) }
                            OutlinedButton(
                                onClick = viewModel::exportSelectedNodeQr,
                                modifier = Modifier.weight(1f).height(40.dp),
                                shape = RoundedCornerShape(12.dp),
                            ) { Text("Экспорт QR", color = Cyan, fontSize = 10.sp) }
                        }
                    }
                }
                if (state.nodes.isEmpty()) {
                    item { EmptyState("Нет конфигураций", "Выбери профиль с узлами или импортируй новую подписку.", onImport) }
                } else {
                    item { OutlinedTextField(value = nodeSearch, onValueChange = { nodeSearch = it }, modifier = Modifier.fillMaxWidth(), singleLine = true, label = { Text("Найти сервер") }, placeholder = { Text("Название, адрес или протокол") }) }
                    val visibleNodes = state.nodes.filter { node -> nodeSearch.isBlank() || node.tag.contains(nodeSearch, true) || node.address.contains(nodeSearch, true) || node.protocol.contains(nodeSearch, true) }
                    if (visibleNodes.isEmpty()) item { Text("Ничего не найдено. Измени поисковый запрос.", color = Muted, fontSize = 11.sp) }
                    items(visibleNodes, key = { "node-${it.tag}" }) { node ->
                        val probeKey = nodeProbeKey(selectedGroup?.id ?: "local", node.tag)
                        NodeRow(
                            node = node,
                            selected = node.tag == state.selectedTag,
                            probeResult = state.probeResults[probeKey],
                            isProbing = probeKey in state.probingNodeKeys,
                            pingEnabled = !state.isTestingLatency && (state.vpn.status == VpnState.Status.DISCONNECTED),
                            onPing = { viewModel.testNode(selectedGroup?.id, node.tag) },
                            onDelete = { pendingDeleteNodeTag = node.tag },
                            onTune = { tuningNodeTag = node.tag },
                        ) { viewModel.selectNode(node.tag) }
                    }
                }
            }
        }
    }

    val editingGroup = state.subscriptionGroups.firstOrNull { it.id == editingGroupId }
    if (editingGroup != null) {
        AlertDialog(
            onDismissRequest = { editingGroupId = null },
            containerColor = Panel,
            title = { Text("Изменить URL подписки", color = TextPrimary) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Новая подписка будет загружена в эту группу. При ошибке старые узлы и URL сохраняются.", color = Muted, fontSize = 11.sp)
                    OutlinedTextField(value = editedUrl, onValueChange = { editedUrl = it }, modifier = Modifier.fillMaxWidth(), singleLine = true, label = { Text("HTTPS subscription URL") })
                }
            },
            confirmButton = { OutlinedButton(onClick = { viewModel.changeSubscriptionUrl(editingGroup.id, editedUrl); editingGroupId = null }) { Text("Проверить и обновить", color = Acid) } },
            dismissButton = { OutlinedButton(onClick = { editingGroupId = null }) { Text("Отмена", color = Muted) } },
        )
    }
    val deletingGroup = state.subscriptionGroups.firstOrNull { it.id == pendingDeleteGroupId }
    if (deletingGroup != null) AlertDialog(
        onDismissRequest = { pendingDeleteGroupId = null },
        containerColor = Panel,
        title = { Text("Удалить группу?", color = TextPrimary) },
        text = { Text("${deletingGroup.name}: будут удалены сохранённый URL, metadata и все узлы только этой группы.", color = Muted) },
        confirmButton = { OutlinedButton(onClick = { viewModel.deleteSubscriptionGroup(deletingGroup.id); pendingDeleteGroupId = null }) { Text("Удалить", color = Color(0xFFFF8B8B)) } },
        dismissButton = { OutlinedButton(onClick = { pendingDeleteGroupId = null }) { Text("Отмена", color = Muted) } },
    )
    val tuningNode = state.nodes.firstOrNull { it.tag == tuningNodeTag }
    if (tuningNode != null) ConnectionProfileDialog(
        node = tuningNode,
        profile = state.connectionProfiles[ConnectionProfilePolicy.key(tuningNode)] ?: ConnectionProfile(),
        vpnActive = state.vpn.isConnected,
        onDismiss = { tuningNodeTag = null },
        onSave = { profile -> viewModel.setConnectionProfile(profile, tuningNode.tag); tuningNodeTag = null },
    )
    val deletingNode = state.nodes.firstOrNull { it.tag == pendingDeleteNodeTag }
    if (deletingNode != null) AlertDialog(
        onDismissRequest = { pendingDeleteNodeTag = null },
        containerColor = Panel,
        title = { Text("Удалить узел?", color = TextPrimary) },
        text = { Text("${deletingNode.tag} будет удалён только из выбранной группы.", color = Muted) },
        confirmButton = { OutlinedButton(onClick = { viewModel.deleteNode(deletingNode.tag); pendingDeleteNodeTag = null }) { Text("Удалить", color = Color(0xFFFF8B8B)) } },
        dismissButton = { OutlinedButton(onClick = { pendingDeleteNodeTag = null }) { Text("Отмена", color = Muted) } },
    )
}

@Composable
private fun NodeRow(
    node: ProxyNode,
    selected: Boolean,
    probeResult: NodeProbeResult?,
    isProbing: Boolean,
    pingEnabled: Boolean,
    onPing: () -> Unit,
    onDelete: () -> Unit,
    onTune: () -> Unit,
    onClick: () -> Unit,
) {
    Card(
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick),
        shape = RoundedCornerShape(15.dp),
        colors = CardDefaults.cardColors(containerColor = if (selected) Color(0xFF18282B) else Panel),
        border = BorderStroke(1.dp, if (selected) Color(0xFF39777A) else Border),
    ) {
        Column(Modifier.fillMaxWidth().padding(13.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Surface(shape = RoundedCornerShape(11.dp), color = if (selected) Color(0xFF254246) else PanelRaised) {
                    Text(node.protocol.take(1).uppercase(), color = if (selected) Cyan else Muted, fontSize = 13.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 13.dp, vertical = 11.dp))
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(node.tag, color = TextPrimary, fontWeight = FontWeight.SemiBold, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("${node.protocol.uppercase()} · ${node.address.ifBlank { "address hidden" }}${node.port?.let { ":$it" } ?: ""}", color = Muted, fontSize = 10.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (selected) StatusPill("ВЫБРАН", true)
            }
            androidx.compose.material3.HorizontalDivider(color = Border)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    if (isProbing) {
                        Text("Проверка соединения…", color = Cyan, fontSize = 10.sp)
                        CircularProgressIndicator(modifier = Modifier.size(14.dp), strokeWidth = 2.dp, color = Cyan)
                    } else if (probeResult != null) {
                        Text(if (probeResult.isReachable) "Доступен · ${probeResult.compactLabel()}" else "Нет ответа", color = if (probeResult.isReachable) Acid else Color(0xFFFF9999), fontSize = 10.sp, fontWeight = FontWeight.Medium)
                        Text("Потери ${probeResult.packetLossPercent}%${probeResult.jitterMs?.let { " · jitter ${it} ms" } ?: ""}", color = Muted, fontSize = 9.sp)
                        when {
                            probeResult.connectionProfile != null -> Text("Автоподбор: ${probeResult.connectionProfile.fingerprint ?: "профиль"}${if (probeResult.connectionProfile.fragmentEnabled == true) " + Fragment" else ""} · проверено ${probeResult.recoveryCandidatesTried}", color = Acid, fontSize = 9.sp)
                            probeResult.recoveryAttempted -> Text("Автоподбор: проверено ${probeResult.recoveryCandidatesTried} вариантов, рабочий не найден", color = Color(0xFFFFC078), fontSize = 9.sp)
                            probeResult.isReachable -> Text("Исходный профиль работает · подбор не требовался", color = Muted, fontSize = 9.sp)
                            else -> Text("Автоподбор доступен для HTTP GET/HEAD и TLS/REALITY TCP", color = Muted, fontSize = 9.sp)
                        }
                    } else Text("Ещё не проверялся", color = Muted, fontSize = 9.sp)
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    OutlinedButton(onClick = onPing, enabled = pingEnabled && !isProbing, contentPadding = PaddingValues(horizontal = 10.dp, vertical = 7.dp)) { Text("Проверить", color = if (pingEnabled) Cyan else Muted, fontSize = 10.sp) }
                    OutlinedButton(onClick = onTune, contentPadding = PaddingValues(horizontal = 5.dp, vertical = 5.dp)) { Text("Настроить", color = Cyan, fontSize = 10.sp) }
                    OutlinedButton(onClick = onDelete, contentPadding = PaddingValues(horizontal = 5.dp, vertical = 5.dp)) { Text("×", color = Color(0xFFFF8B8B), fontSize = 14.sp) }
                }
            }
        }
    }
}
@Composable
private fun ConnectionProfileDialog(
    node: ProxyNode,
    profile: ConnectionProfile,
    vpnActive: Boolean,
    onDismiss: () -> Unit,
    onSave: (ConnectionProfile) -> Unit,
) {
    var draft by remember(node.tag) { mutableStateOf(profile) }
    var fingerprintExpanded by rememberSaveable(node.tag) { mutableStateOf(false) }
    var validationError by rememberSaveable(node.tag) { mutableStateOf<String?>(null) }
    val fingerprintSupported = ConnectionProfilePolicy.supportsFingerprint(node)
    val fragmentSupported = ConnectionProfilePolicy.supportsTlsRecovery(node)
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Panel,
        title = {
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text("Параметры соединения", color = TextPrimary)
                Text(node.tag, color = Muted, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        },
        text = {            Column(Modifier.height(440.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Обычный режим — «Авто»: используются параметры, импортированные вместе с узлом.", color = Muted, fontSize = 11.sp, lineHeight = 14.sp)
                FeatureCard {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                        Column(Modifier.weight(1f)) {
                            Text("TLS fingerprint", color = TextPrimary, fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                            Text(draft.fingerprint ?: "Авто · из профиля", color = Cyan, fontSize = 11.sp)
                        }
                        OutlinedButton(onClick = { fingerprintExpanded = !fingerprintExpanded }, enabled = fingerprintSupported) { Text(if (fingerprintExpanded) "Свернуть" else "Изменить", color = if (fingerprintSupported) Cyan else Muted, fontSize = 10.sp) }
                    }
                    if (!fingerprintSupported) Text("Этот узел не использует TLS/REALITY fingerprint.", color = Muted, fontSize = 10.sp)
                    if (fingerprintExpanded && fingerprintSupported) {
                        val choices = listOf(null to "Авто · из профиля") + ConnectionProfile.FINGERPRINTS.map { it to it }
                        choices.forEach { (value, label) ->
                            Row(Modifier.fillMaxWidth().clickable { draft = draft.copy(fingerprint = value) }.padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                                RadioButton(selected = draft.fingerprint == value, onClick = { draft = draft.copy(fingerprint = value) })
                                Text(label, color = TextPrimary, fontSize = 11.sp)
                            }
                        }
                    }
                }
                FeatureCard {
                    Text("TLS fragmentation", color = TextPrimary, fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                    Text("Разделяет TLS ClientHello на части. Поддерживается только совместимыми TLS/REALITY TCP узлами.", color = Muted, fontSize = 10.sp, lineHeight = 13.sp)
                    if (!fragmentSupported) Text("Для этого транспорта Fragment недоступен.", color = Muted, fontSize = 10.sp)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        listOf(null to "Авто", false to "Выкл.", true to "Вкл.").forEach { (value, label) ->
                            Surface(Modifier.weight(1f).clickable(enabled = fragmentSupported) { draft = draft.copy(fragmentEnabled = value) }, color = if (draft.fragmentEnabled == value) Color(0xFF254044) else PanelRaised, shape = RoundedCornerShape(8.dp), border = BorderStroke(1.dp, if (draft.fragmentEnabled == value) Cyan else Border)) {
                                Text(label, color = if (draft.fragmentEnabled == value) Cyan else Muted, fontSize = 10.sp, modifier = Modifier.padding(vertical = 9.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                            }
                        }
                    }
                    if (draft.fragmentEnabled == true && fragmentSupported) {
                        OutlinedTextField(value = draft.fragmentLengths, onValueChange = { draft = draft.copy(fragmentLengths = it) }, modifier = Modifier.fillMaxWidth(), singleLine = true, label = { Text("Размер частей · bytes") })
                        OutlinedTextField(value = draft.fragmentDelays, onValueChange = { draft = draft.copy(fragmentDelays = it) }, modifier = Modifier.fillMaxWidth(), singleLine = true, label = { Text("Интервал · ms") })
                    }
                }
                FeatureCard {
                    Text("Multiplexing (Mux)", color = TextPrimary, fontWeight = FontWeight.SemiBold, fontSize = 12.sp)
                    Text("Объединяет несколько логических TCP-потоков. Не исправляет ошибки первичного TLS handshake.", color = Muted, fontSize = 10.sp, lineHeight = 13.sp)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        listOf(null to "Авто", false to "Выкл.", true to "Вкл.").forEach { (value, label) ->
                            Surface(Modifier.weight(1f).clickable { draft = draft.copy(muxEnabled = value) }, color = if (draft.muxEnabled == value) Color(0xFF254044) else PanelRaised, shape = RoundedCornerShape(8.dp), border = BorderStroke(1.dp, if (draft.muxEnabled == value) Cyan else Border)) {
                                Text(label, color = if (draft.muxEnabled == value) Cyan else Muted, fontSize = 10.sp, modifier = Modifier.padding(vertical = 9.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                            }
                        }
                    }
                    if (draft.muxEnabled == true) {
                        OutlinedTextField(value = draft.muxConcurrency.toString(), onValueChange = { draft = draft.copy(muxConcurrency = it.toIntOrNull()?.coerceIn(1, 128) ?: draft.muxConcurrency) }, modifier = Modifier.fillMaxWidth(), singleLine = true, label = { Text("TCP concurrency · 1–128") })
                        OutlinedTextField(value = draft.xudpConcurrency.toString(), onValueChange = { draft = draft.copy(xudpConcurrency = it.toIntOrNull()?.coerceIn(1, 1024) ?: draft.xudpConcurrency) }, modifier = Modifier.fillMaxWidth(), singleLine = true, label = { Text("XUDP concurrency · 1–1024") })
                    }
                }
                if (vpnActive) Text("VPN активен. Изменения будут сохранены и применятся при следующем подключении.", color = Acid, fontSize = 10.sp)
                else Text("Профиль хранится отдельно от подписки и не меняет исходный импортированный конфиг.", color = Muted, fontSize = 10.sp, lineHeight = 13.sp)
                validationError?.let { Text(it, color = Color(0xFFFF9999), fontSize = 10.sp, lineHeight = 13.sp) }
            }
        },
        confirmButton = { OutlinedButton(onClick = { runCatching { ConnectionProfilePolicy.apply(node.outboundJson, draft) }.onSuccess { validationError = null; onSave(draft) }.onFailure { validationError = it.message ?: "Параметры несовместимы с этим узлом" } }) { Text("Сохранить", color = Acid) } },
        dismissButton = {
            Row {
                OutlinedButton(onClick = { onSave(ConnectionProfile()) }) { Text("Сбросить", color = Muted) }
                OutlinedButton(onClick = onDismiss) { Text("Отмена", color = Muted) }
            }
        },
    )
}
@Composable
private fun RoutingScreen(state: MainUiState, viewModel: MainViewModel) {
    val uriHandler = LocalUriHandler.current
    var query by rememberSaveable { mutableStateOf("") }
    var showTrackerDomains by rememberSaveable { mutableStateOf(false) }
    var showTorTransportDetails by rememberSaveable { mutableStateOf(false) }
    var showAdvancedRouting by rememberSaveable { mutableStateOf(false) }
    val filteredApps = state.installedApps.filter {
        query.isBlank() || it.label.contains(query, true) || it.packageName.contains(query, true)
    }
    LazyColumn(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxSize()) {
        item {
            ScreenTitle("Маршрутизация", "Per-app routing · DNS · tracker filtering")
            FeatureCard {
                SectionLabel("PER-APP ROUTING")
                Text("Какие приложения используют VPN", color = TextPrimary, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                RoutingModeRow(state.appRoutingMode, viewModel::setAppRoutingMode)
                Text(
                    when (state.appRoutingMode) {
                        AppRoutingMode.ALL -> "Весь трафик устройства проходит через туннель."
                        AppRoutingMode.ONLY_SELECTED -> "Через VPN идут только приложения из выбранного списка. Остальные используют обычную сеть без защиты этого VPN."
                        AppRoutingMode.EXCLUDE_SELECTED -> "Выбранные приложения обходят VPN и используют системную сеть напрямую."
                    },
                    color = Muted, fontSize = 11.sp, lineHeight = 15.sp,
                )
                Text("${state.selectedPackages.size} selected · ${state.installedApps.size} available", color = Cyan, fontSize = 11.sp)
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                    label = { Text("Найти приложение") },
                )
                if (state.installedApps.isEmpty()) {
                    Text("Список приложений загружается или недоступен. Проверь разрешение QUERY_ALL_PACKAGES.", color = Muted, fontSize = 11.sp)
                } else {
                    Column(Modifier.height(300.dp)) {
                        LazyColumn(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            items(filteredApps, key = { it.packageName }) { app -> AppChoice(app, app.packageName in state.selectedPackages) { viewModel.togglePackage(app.packageName) } }
                        }
                    }
                }
                if (state.vpn.isConnected) Text("Изменения вступят в силу после отключения и повторного подключения VPN.", color = Acid, fontSize = 11.sp)
            }
        }
        item {
            FeatureCard {
                SectionLabel("DNS CONTROL")
                Text("Зашифрованный DNS upstream", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Text("DNS-запросы приложений перехватываются внутри TUN и направляются во встроенный DNS Xray через DoH.", color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
                DnsProviderRow(state.dnsSettings.provider, viewModel::setDnsProvider)
                if (state.dnsSettings.provider == DnsProvider.CUSTOM) {
                    OutlinedTextField(
                        value = state.dnsSettings.customDohUrl,
                        onValueChange = viewModel::setCustomDohUrl,
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("Custom DoH URL (IP literal)") },
                        placeholder = { Text("https://203.0.113.53/dns-query") },
                    )
                    Text("Требуется IP-адрес в URL, чтобы не выполнять bootstrap DNS-запрос мимо туннеля.", color = Muted, fontSize = 10.sp)
                }
                Text("Resolver: ${state.dnsSettings.dohUrl}", color = Cyan, fontSize = 10.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (state.vpn.isConnected) Text("Новая DNS-конфигурация применится после переподключения.", color = Acid, fontSize = 11.sp)
            }
        }
        item {
            FeatureCard {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        SectionLabel("TRACKER PROTECTION")
                        Text("Блокировка трекеров", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                        Text("Локальный доменный список для DNS refusal и Xray blackhole routing.", color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
                    }
                    Switch(checked = state.trackerProtection, onCheckedChange = viewModel::setTrackerProtection)
                }
                Text("${runCatching { state.trackerDomainsText.lineSequence().count { it.substringBefore('#').isNotBlank() } }.getOrDefault(0)} entries", color = Cyan, fontSize = 11.sp)
                OutlinedButton(onClick = { showTrackerDomains = !showTrackerDomains }, contentPadding = PaddingValues(0.dp)) { Text(if (showTrackerDomains) "Скрыть список доменов" else "Настроить список доменов", color = Cyan, fontSize = 10.sp) }
                if (showTrackerDomains) OutlinedTextField(
                    value = state.trackerDomainsText,
                    onValueChange = viewModel::setTrackerDomains,
                    modifier = Modifier.fillMaxWidth(),
                    minLines = 5,
                    maxLines = 9,
                    label = { Text("Один домен на строку") },
                    placeholder = { Text("doubleclick.net\ngoogle-analytics.com") },
                )
                Text("Список хранится локально. Включение фильтра может блокировать аналитику, рекламные SDK и отдельные функции сайтов.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                if (state.vpn.isConnected) Text("Изменения применятся после переподключения.", color = Acid, fontSize = 11.sp)
            }
        }
        item {
            FeatureCard {
                SectionLabel("TOR / ARTI · CONNECTION TOPOLOGY")
                Text("Выбери, где именно должен находиться Tor в маршруте", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                Text("Tor Direct — Arti подключается напрямую. Proxy → Tor — Arti использует выбранную proxy chain для bootstrap. Tor → Proxy — соединение с proxy node устанавливается через Tor.", color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
                Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    listOf(
                        TorConnectionMode.DISABLED to "Tor выключен",
                        TorConnectionMode.TOR_DIRECT to "Tor Direct",
                        TorConnectionMode.PROXY_TO_TOR to "Proxy → Tor · прокси для подключения Arti",
                        TorConnectionMode.TOR_TO_PROXY to "Tor → Proxy · прокси-узел за Tor",
                    ).forEach { (mode, label) ->
                        Row(Modifier.fillMaxWidth().clickable(enabled = mode == TorConnectionMode.DISABLED || state.torRuntimeBundled) { viewModel.setTorMode(mode) }.padding(vertical = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                            RadioButton(selected = (if (state.torSettings.enabled) state.torSettings.mode else TorConnectionMode.DISABLED) == mode, onClick = { viewModel.setTorMode(mode) }, enabled = mode == TorConnectionMode.DISABLED || state.torRuntimeBundled)
                            Text(label, color = Color.White, fontSize = 11.sp)
                        }
                    }
                }
                Text(if (state.torRuntimeBundled) "Arti ready · local SOCKS endpoint rotates each VPN session" else "Arti executable not found in extracted native libraries", color = if (state.torRuntimeBundled) Cyan else Color(0xFFFFC078), fontSize = 10.sp)
                Text(if (state.torPtHelperBundled) "Lyrebird ARM64 · obfs4 / Snowflake / WebTunnel available" else "Lyrebird ARM64 helper not bundled · PT modes unavailable", color = if (state.torPtHelperBundled) Cyan else Color(0xFFFFC078), fontSize = 10.sp)
                if (!state.torRuntimeBundled) Text(state.torRuntimeDiagnostic, color = Muted, fontSize = 10.sp)
                OutlinedButton(onClick = { showTorTransportDetails = !showTorTransportDetails }, contentPadding = PaddingValues(0.dp)) { Text(if (showTorTransportDetails) "Скрыть транспорт Tor" else "Настроить входной транспорт Tor", color = Cyan, fontSize = 10.sp) }
                if (showTorTransportDetails) {
                Text("ВХОДНОЙ ТРАНСПОРТ", color = Acid, fontSize = 10.sp, fontWeight = FontWeight.Bold)
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    listOf(
                        TorTransportMode.DIRECT to "Direct · без bridge",
                        TorTransportMode.BRIDGE to "Vanilla Bridge · существующий режим",
                        TorTransportMode.OBFS4 to "obfs4 · Lyrebird",
                        TorTransportMode.SNOWFLAKE to "Snowflake · встроенные defaults",
                        TorTransportMode.WEBTUNNEL to "WebTunnel · Lyrebird",
                    ).forEach { (transport, label) ->
                        val selected = state.torSettings.transport == transport
                        val available = !transport.requiresHelper || state.torPtHelperBundled
                        Row(
                            Modifier.fillMaxWidth().clickable(enabled = available) { viewModel.setTorTransport(transport) }.padding(vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(selected = selected, onClick = { viewModel.setTorTransport(transport) }, enabled = available)
                            Text(label, color = if (available) Color.White else Muted, fontSize = 11.sp)
                        }
                    }
                }
                when (state.torSettings.transport) {
                    TorTransportMode.DIRECT -> Text("Tor подключается напрямую к сети. Bridge не используется.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                    TorTransportMode.SNOWFLAKE -> {
                        Text("Используются встроенные параметры Snowflake из Tor Project (набор от ${TorSettings.SNOWFLAKE_DEFAULTS_UPDATED}). Обычно ничего вставлять не нужно; ниже можно задать собственные Snowflake bridge lines.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                        OutlinedTextField(value = state.torSettings.bridgesText, onValueChange = viewModel::setTorBridges, modifier = Modifier.fillMaxWidth(), minLines = 2, maxLines = 5,
                            label = { Text("Snowflake bridge override (optional)") }, placeholder = { Text("snowflake 192.0.2.3:80 FINGERPRINT fingerprint=… url=https://… fronts=… ice=stun:…") })
                    }
                    TorTransportMode.BRIDGE, TorTransportMode.OBFS4, TorTransportMode.WEBTUNNEL -> {
                        val hint = when (state.torSettings.transport) {
                            TorTransportMode.BRIDGE -> "IP:PORT FINGERPRINT"
                            TorTransportMode.OBFS4 -> "obfs4 IP:PORT FINGERPRINT cert=… iat-mode=0"
                            TorTransportMode.WEBTUNNEL -> "webtunnel HOST:PORT FINGERPRINT url=https://… ver=0.0.1"
                            else -> ""
                        }
                        OutlinedTextField(value = state.torSettings.bridgesText, onValueChange = viewModel::setTorBridges, modifier = Modifier.fillMaxWidth(), minLines = 2, maxLines = 5,
                            label = { Text("${state.torSettings.transport.name} bridge lines") }, placeholder = { Text(hint) })
                        OutlinedButton(onClick = { uriHandler.openUri("https://bridges.torproject.org/") }, contentPadding = PaddingValues(0.dp)) {
                            Text("Получить bridge через Tor Project / BridgeDB ↗", color = Cyan, fontSize = 10.sp)
                        }
                        Text("Для obfs4 и WebTunnel нужен соответствующий bridge line. Вставляй только адрес, полученный от доверенного источника Tor Project. Hostname разрешён только для WebTunnel.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                    }
                }
                if (state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.PROXY_TO_TOR) Text("В Chain Studio выбери proxy hops для bootstrap Arti.", color = Acid, fontSize = 10.sp)
                if (state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_TO_PROXY) Text("В Chain Studio выбери proxy chain для маршрута через Tor.", color = Acid, fontSize = 10.sp)
                if (state.vpn.isConnected) Text("Изменения топологии применятся после переподключения VPN.", color = Acid, fontSize = 10.sp)
                }
            }
        }
        item {
            FeatureCard {
                SectionLabel("SNIFFING POLICY")
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                    Column(Modifier.weight(1f)) {
                        Text("Выбор правила по домену", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                        Text("Xray использует найденное доменное имя для маршрутизации, но сохраняет исходный IP назначения.", color = Muted, fontSize = 10.sp, lineHeight = 13.sp)
                    }
                    Switch(checked = state.sniffingRouteOnly, onCheckedChange = viewModel::setSniffingRouteOnly)
                }
                if (state.vpn.isConnected) Text("Изменение применяется при следующем подключении.", color = Acid, fontSize = 9.sp)
            }
        }
        item {
            FeatureCard {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        SectionLabel("ЭКСПЕРТНЫЕ ПРАВИЛА")
                        Text("Тонкая маршрутизация по доменам, IP, портам и протоколам", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                        Text(if (state.advancedRoutingText.isBlank()) "Правила не заданы" else "Сохранены пользовательские правила", color = Muted, fontSize = 10.sp)
                    }
                    OutlinedButton(onClick = { showAdvancedRouting = !showAdvancedRouting }) { Text(if (showAdvancedRouting) "Свернуть" else "Открыть", color = Cyan, fontSize = 10.sp) }
                }
                if (showAdvancedRouting) {
                val effectiveTorMode = if (state.torSettings.enabled) state.torSettings.mode else TorConnectionMode.DISABLED
                val selectedOutbound = state.chainTags.lastOrNull() ?: state.selectedTag ?: "node-a"
                val sampleRules = when (effectiveTorMode) {
                    TorConnectionMode.TOR_DIRECT, TorConnectionMode.PROXY_TO_TOR -> "DOMAIN|example.com|dropoff-tor\nDOMAIN|ads.example|dropoff-block\nPORT|443|tcp|dropoff-tor"
                    TorConnectionMode.TOR_TO_PROXY -> "DOMAIN|example.com|$selectedOutbound\nNETWORK|udp|dropoff-tor\nDOMAIN|ads.example|dropoff-block"
                    TorConnectionMode.DISABLED -> "DOMAIN|example.com|$selectedOutbound\nDOMAIN|ads.example|dropoff-block\nNETWORK|udp|dropoff-direct"
                }
                AdvancedRoutingVisualEditor(
                    raw = state.advancedRoutingText,
                    allowedOutbounds = when (effectiveTorMode) {
                        TorConnectionMode.TOR_DIRECT, TorConnectionMode.PROXY_TO_TOR -> setOf("dropoff-tor", "dropoff-block")
                        TorConnectionMode.TOR_TO_PROXY -> (if (state.chainTags.isEmpty()) setOfNotNull(state.selectedTag) else state.chainTags.toSet()) + setOf("dropoff-tor", "dropoff-block")
                        TorConnectionMode.DISABLED -> state.nodes.map { it.tag }.toSet() + setOf("dropoff-direct", "dropoff-block")
                    },
                    onChange = viewModel::setAdvancedRoutingText,
                )
                val allowedOutbounds = when (effectiveTorMode) {
                    TorConnectionMode.TOR_DIRECT, TorConnectionMode.PROXY_TO_TOR -> setOf("dropoff-tor", "dropoff-block")
                    TorConnectionMode.TOR_TO_PROXY -> (if (state.chainTags.isEmpty()) setOfNotNull(state.selectedTag) else state.chainTags.toSet()) + setOf("dropoff-tor", "dropoff-block")
                    TorConnectionMode.DISABLED -> state.nodes.map { it.tag }.toSet() + setOf("dropoff-direct", "dropoff-block")
                }
                val routingValidation = remember(state.advancedRoutingText, allowedOutbounds) {
                    runCatching { AdvancedRoutingPolicy.parse(state.advancedRoutingText, allowedOutbounds).size }
                }
                Text(routingValidation.fold({ "Проверка: OK · $it правил" }, { "Ошибка: ${it.message ?: "неверное правило"}" }),
                    color = if (routingValidation.isSuccess) Acid else Color(0xFFFF8888), fontSize = 10.sp)
                Text("Правила применяются сверху вниз. Первое совпадение выигрывает. Outbound должен существовать в текущем режиме маршрутизации; неизвестный tag блокирует запуск.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                Text("Маршрут определяется первым совпавшим правилом. Если не уверен в параметре — оставь стандартный профиль маршрутизации.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                Text("Пример для текущего режима:\n$sampleRules", color = Cyan, fontSize = 10.sp, lineHeight = 14.sp)
                }
            }
        }
    }
}

private fun routingKindLabel(kind: String): String = when (kind) {
    "DOMAIN" -> "Домен"
    "DOMAIN_SUFFIX" -> "Домен и поддомены"
    "DOMAIN_KEYWORD" -> "Часть домена"
    "DOMAIN_REGEX" -> "Регулярное выражение"
    "GEOSITE" -> "Категория сайтов"
    "IP" -> "IP / CIDR"
    "GEOIP" -> "Страна / регион IP"
    "SOURCE_IP" -> "IP источника"
    "PORT" -> "Порт"
    "SOURCE_PORT" -> "Порт источника"
    "NETWORK" -> "Тип сети"
    "PROTOCOL" -> "Протокол"
    "USER" -> "Пользователь"
    else -> kind
}
@Composable
private fun AdvancedRoutingVisualEditor(raw: String, allowedOutbounds: Set<String>, onChange: (String) -> Unit) {
    var showAdd by rememberSaveable { mutableStateOf(false) }
    var kind by rememberSaveable { mutableStateOf("DOMAIN") }
    var matcher by rememberSaveable { mutableStateOf("") }
    var network by rememberSaveable { mutableStateOf("tcp") }
    var outbound by rememberSaveable { mutableStateOf(allowedOutbounds.firstOrNull().orEmpty()) }
    val parsed = remember(raw, allowedOutbounds) { runCatching { AdvancedRoutingPolicy.parse(raw, allowedOutbounds) } }
    val presets = buildList {
        if ("dropoff-block" in allowedOutbounds) add("Блокировка трекеров" to listOf(
            "DOMAIN_SUFFIX|doubleclick.net|dropoff-block",
            "DOMAIN_SUFFIX|google-analytics.com|dropoff-block",
        ))
        if ("dropoff-direct" in allowedOutbounds) add("Локальные сети напрямую" to listOf(
            "IP|10.0.0.0/8|dropoff-direct",
            "IP|172.16.0.0/12|dropoff-direct",
            "IP|192.168.0.0/16|dropoff-direct",
        ))
        allowedOutbounds.firstOrNull { !it.startsWith("dropoff-") }?.let { tag ->
            add("Пример домена через сервер" to listOf("DOMAIN_SUFFIX|example.com|$tag"))
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
        if (presets.isNotEmpty()) {
            Text("Быстрые шаблоны", color = Muted, fontSize = 10.sp)
            presets.forEach { (title, lines) ->
                OutlinedButton(onClick = {
                    val next = (raw.lineSequence().filter(String::isNotBlank).toList() + lines).joinToString("\n")
                    runCatching { AdvancedRoutingPolicy.parse(next, allowedOutbounds) }.onSuccess { onChange(next) }
                }, modifier = Modifier.fillMaxWidth()) { Text(title, color = Cyan, fontSize = 10.sp) }
            }
        }
        parsed.onSuccess { rules ->
            if (rules.isEmpty()) Text("Пользовательских правил пока нет.", color = Muted, fontSize = 10.sp)
            rules.forEachIndexed { index, rule ->
                Surface(color = PanelRaised, shape = RoundedCornerShape(9.dp), border = BorderStroke(1.dp, Border)) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 9.dp, vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("${index + 1}. ${routingKindLabel(rule.kind.name)} · ${rule.matcher}", color = TextPrimary, fontSize = 10.sp, fontWeight = FontWeight.Medium)
                            Text("→ ${rule.outboundTag}", color = Cyan, fontSize = 9.sp)
                        }
                        Row {
                            OutlinedButton(onClick = { if (index > 0) { val reordered = rules.toMutableList(); val item = reordered.removeAt(index); reordered.add(index - 1, item); onChange(reordered.joinToString("\n") { advancedRuleText(it) }) } }, enabled = index > 0, contentPadding = PaddingValues(2.dp)) { Text("↑", color = if (index > 0) Cyan else Muted, fontSize = 11.sp) }
                            OutlinedButton(onClick = { if (index < rules.lastIndex) { val reordered = rules.toMutableList(); val item = reordered.removeAt(index); reordered.add(index + 1, item); onChange(reordered.joinToString("\n") { advancedRuleText(it) }) } }, enabled = index < rules.lastIndex, contentPadding = PaddingValues(2.dp)) { Text("↓", color = if (index < rules.lastIndex) Cyan else Muted, fontSize = 11.sp) }
                            OutlinedButton(onClick = { onChange(rules.filterIndexed { i, _ -> i != index }.joinToString("\n") { advancedRuleText(it) }) }, contentPadding = PaddingValues(2.dp)) { Text("×", color = Color(0xFFFF9999), fontSize = 12.sp) }
                        }
                    }
                }
            }
        }.onFailure { Text("Правила требуют исправления: ${it.message}", color = Color(0xFFFF9999), fontSize = 10.sp) }
        OutlinedButton(onClick = { outbound = allowedOutbounds.firstOrNull().orEmpty(); showAdd = true }, enabled = allowedOutbounds.isNotEmpty(), modifier = Modifier.fillMaxWidth()) { Text("＋ Добавить правило", color = Cyan, fontSize = 11.sp) }
    }
    if (showAdd) AlertDialog(
        onDismissRequest = { showAdd = false },
        title = { Text("Новое routing rule") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                Text("Тип условия", color = Muted, fontSize = 10.sp)
                listOf("DOMAIN", "DOMAIN_SUFFIX", "DOMAIN_KEYWORD", "DOMAIN_REGEX", "GEOSITE", "IP", "GEOIP", "SOURCE_IP", "PORT", "SOURCE_PORT", "NETWORK", "PROTOCOL", "USER").chunked(3).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        row.forEach { value ->
                            Surface(modifier = Modifier.weight(1f).clickable { kind = value }, color = if (kind == value) Color(0xFF263F40) else PanelRaised, shape = RoundedCornerShape(7.dp)) { Text(routingKindLabel(value), color = if (kind == value) Cyan else Muted, fontSize = 8.sp, modifier = Modifier.padding(horizontal = 2.dp, vertical = 8.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center, maxLines = 1) }
                        }
                        repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
                OutlinedTextField(value = matcher, onValueChange = { matcher = it }, singleLine = true, label = { Text(when (kind) { "DOMAIN", "DOMAIN_SUFFIX" -> "example.com"; "DOMAIN_KEYWORD" -> "example"; "DOMAIN_REGEX" -> ".*\\\\.example\\\\.com"; "GEOSITE" -> "category-ads-all"; "IP", "SOURCE_IP" -> "192.0.2.0/24"; "GEOIP" -> "private"; "PORT", "SOURCE_PORT" -> "443 или 1000-2000"; "NETWORK" -> "tcp / udp / tcp,udp"; "PROTOCOL" -> "http / tls / bittorrent / quic"; else -> "user@example.com" }) })
                if (kind == "PORT") OutlinedTextField(value = network, onValueChange = { network = it }, singleLine = true, label = { Text("Network") })
                Text("Outbound", color = TextPrimary, fontSize = 11.sp)
                allowedOutbounds.forEach { tag -> Row(Modifier.fillMaxWidth().clickable { outbound = tag }, verticalAlignment = Alignment.CenterVertically) { RadioButton(selected = outbound == tag, onClick = { outbound = tag }); Text(tag, color = TextPrimary, fontSize = 10.sp) } }
            }
        },
        confirmButton = { OutlinedButton(onClick = {
            val line = if (kind == "PORT") "PORT|$matcher|$network|$outbound" else "$kind|$matcher|$outbound"
            val next = (raw.lineSequence().filter(String::isNotBlank).toList() + line).joinToString("\n")
            runCatching { AdvancedRoutingPolicy.parse(next, allowedOutbounds) }.onSuccess { onChange(next); matcher = ""; showAdd = false }
        }, enabled = matcher.isNotBlank() && outbound in allowedOutbounds) { Text("Добавить") } },
        dismissButton = { OutlinedButton(onClick = { showAdd = false }) { Text("Отмена") } },
    )
}

private fun advancedRuleText(rule: digital.dropoff.mobile.routing.AdvancedRoutingRule): String =
    if (rule.kind == digital.dropoff.mobile.routing.AdvancedRoutingRule.Kind.PORT) "PORT|${rule.matcher}|${rule.network}|${rule.outboundTag}"
    else "${rule.kind.name}|${rule.matcher}|${rule.outboundTag}"

@Composable
private fun RoutingModeRow(selected: AppRoutingMode, onSelect: (AppRoutingMode) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        listOf(
            AppRoutingMode.ALL to "Все приложения",
            AppRoutingMode.ONLY_SELECTED to "Только выбранные",
            AppRoutingMode.EXCLUDE_SELECTED to "Все, кроме выбранных",
        ).forEach { (mode, label) ->
            Row(Modifier.fillMaxWidth().clickable { onSelect(mode) }.padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                RadioButton(selected = selected == mode, onClick = { onSelect(mode) })
                Text(label, color = if (selected == mode) Acid else Color.White, fontSize = 11.sp)
            }        }
    }
}

@Composable
private fun AppChoice(app: InstalledApp, selected: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 3.dp, vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
        Checkbox(checked = selected, onCheckedChange = { onClick() })
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(app.label, color = Color.White, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(app.packageName, color = Muted, fontSize = 9.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (app.isSystem) Text("SYSTEM", color = Muted, fontSize = 8.sp)
    }
}

@Composable
private fun DnsProviderRow(selected: DnsProvider, onSelect: (DnsProvider) -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        listOf(
            DnsProvider.CLOUDFLARE to "Cloudflare",
            DnsProvider.GOOGLE to "Google",
            DnsProvider.QUAD9 to "Quad9",
            DnsProvider.CUSTOM to "Custom",
        ).forEach { (provider, label) ->
            Surface(
                modifier = Modifier.weight(1f).clickable { onSelect(provider) },
                color = if (provider == selected) Color(0xFF26351F) else Color(0xFF1A2021),
                shape = RoundedCornerShape(8.dp),
                border = BorderStroke(1.dp, if (provider == selected) Acid else Border),
            ) {
                Text(label, color = if (provider == selected) Acid else Muted, fontSize = 9.sp, modifier = Modifier.padding(vertical = 9.dp).fillMaxWidth(), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            }
        }
    }
}

@Composable
private fun ChainScreen(state: MainUiState, viewModel: MainViewModel) {
    LazyColumn(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxSize()) {
        item {
            ScreenTitle("Chain Studio", "Entry → Intermediate → Exit")
            FeatureCard {
                SectionLabel("ACTIVE CHAIN")
                Text("Порядок построения", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                if (state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_TO_PROXY) {
                    Row(Modifier.fillMaxWidth().padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(28.dp).clip(CircleShape).background(Color(0xFF20352F)), contentAlignment = Alignment.Center) { Text("T", color = Cyan, fontSize = 11.sp, fontWeight = FontWeight.Bold) }
                        Spacer(Modifier.width(8.dp))
                        Column(Modifier.weight(1f)) {
                            Text("Tor / Arti", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                            Text("HOP 1 · proxy connection through Tor", color = Cyan, fontSize = 9.sp)
                        }
                        OutlinedButton(onClick = { viewModel.setTorMode(TorConnectionMode.DISABLED) }) { Text("Убрать", color = Color(0xFFFF8888), fontSize = 10.sp) }
                    }
                }
                if (state.chainTags.isEmpty()) {
                    val singleNode = state.nodes.firstOrNull { it.tag == state.selectedTag }
                    val topologyHint = when {
                        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_TO_PROXY -> "После Tor соединение направляется через выбранный proxy: ${singleNode?.tag ?: "не выбран"}."
                        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.PROXY_TO_TOR -> "Выбранный proxy ${singleNode?.tag ?: "не выбран"} используется для bootstrap Arti; пользовательский трафик выходит через Tor."
                        state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_DIRECT -> "Tor Direct — единственный egress. Proxy nodes не участвуют в пользовательском маршруте."
                        else -> "Сейчас используется один выбранный узел. Добавь несколько узлов, чтобы построить цепочку."
                    }
                    Text(topologyHint, color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
                } else {
                    state.chainTags.forEachIndexed { index, tag ->
                        val node = state.nodes.firstOrNull { it.tag == tag }
                        Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.size(28.dp).clip(CircleShape).background(Color(0xFF26351F)), contentAlignment = Alignment.Center) {
                                Text("${index + (if (state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_TO_PROXY) 2 else 1)}", color = Acid, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                            }
                            Spacer(Modifier.width(8.dp))
                            Column(Modifier.weight(1f)) {
                                Text(node?.tag ?: tag, color = Color.White, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(if (state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.TOR_TO_PROXY) { if (index == state.chainTags.lastIndex) "EXIT · proxy egress" else "PROXY HOP · tunneled through Tor" } else { if (index == 0) "ENTRY · transport origin" else if (index == state.chainTags.lastIndex) "EXIT · final egress" else "HOP · relay" }, color = Muted, fontSize = 9.sp)
                            }
                            OutlinedButton(onClick = { viewModel.moveChainNode(index, -1) }, enabled = index > 0) { Text("↑", color = Acid) }
                            OutlinedButton(onClick = { viewModel.moveChainNode(index, 1) }, enabled = index < state.chainTags.lastIndex) { Text("↓", color = Acid) }
                            OutlinedButton(onClick = { viewModel.removeChainNode(tag) }) { Text("×", color = Color(0xFFFF8888)) }
                        }
                    }
                    OutlinedButton(onClick = viewModel::clearChain, modifier = Modifier.fillMaxWidth()) { Text("Сбросить цепочку", color = Muted) }
                }
                if (state.torSettings.enabled && state.torSettings.mode == TorConnectionMode.PROXY_TO_TOR) {
                    Row(Modifier.fillMaxWidth().background(Color(0xFF172A27), RoundedCornerShape(8.dp)).padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("TOR", color = Cyan, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                        Spacer(Modifier.width(9.dp))
                        Column {
                            Text("Arti egress", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                            Text("FINAL HOP · proxy chain is Arti bootstrap underlay", color = Cyan, fontSize = 9.sp)
                        }
                    }
                }
                if (state.torRuntimeBundled && (!state.torSettings.enabled || state.torSettings.mode != TorConnectionMode.TOR_TO_PROXY)) {
                    OutlinedButton(onClick = { viewModel.setTorMode(TorConnectionMode.TOR_TO_PROXY) }, modifier = Modifier.fillMaxWidth()) {
                        Text("＋ Добавить Tor как первый hop", color = Cyan)
                    }
                }
                Text("Изменения цепочки вступят в силу после переподключения.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
            }
        }
        item {
            FeatureCard {
                SectionLabel("ADD HOP")
                Text("Доступные узлы", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                Text("Максимум ${XrayConfigFactory.MAX_CHAIN_HOPS} узла. Повтор одного узла запрещён.", color = Muted, fontSize = 10.sp)
            }
        }
        items(state.nodes.filter { it.tag !in state.chainTags }, key = { it.tag }) { node ->
            Row(Modifier.fillMaxWidth().background(Panel, RoundedCornerShape(10.dp)).padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(node.tag, color = Color.White, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("${node.protocol.uppercase()} · ${node.address}", color = Muted, fontSize = 9.sp)
                }
                OutlinedButton(onClick = { viewModel.addNodeToChain(node.tag) }, enabled = state.chainTags.size < XrayConfigFactory.MAX_CHAIN_HOPS, shape = RoundedCornerShape(8.dp)) {
                    Text("＋ Добавить", color = Acid, fontSize = 10.sp)
                }
            }
        }
        if (state.nodes.isEmpty()) item { FeatureCard { Text("Нет узлов", color = Color.White, fontWeight = FontWeight.SemiBold); Text("Сначала импортируй подписку на экране «Узлы».", color = Muted, fontSize = 11.sp) } }
    }
}

@Composable
private fun LogsScreen(state: MainUiState, viewModel: MainViewModel) {
    LaunchedEffect(Unit) { viewModel.refreshRuntimeLogs() }

    LazyColumn(
        verticalArrangement = Arrangement.spacedBy(9.dp),
        modifier = Modifier.fillMaxSize(),
    ) {
        item {
            ScreenTitle("Логи и Logcat", "Локальная диагностика · app-private storage")
            FeatureCard {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Button(
                        onClick = viewModel::refreshRuntimeLogs,
                        enabled = !state.isLoadingLogs,
                        modifier = Modifier.weight(1f),
                        colors = ButtonDefaults.buttonColors(containerColor = Acid, contentColor = Color(0xFF11170C)),
                    ) {
                        Text(if (state.isLoadingLogs) "ЧТЕНИЕ…" else "ОБНОВИТЬ")
                    }
                    OutlinedButton(
                        onClick = viewModel::shareRuntimeLogs,
                        enabled = !state.isLoadingLogs,
                        modifier = Modifier.weight(1f),
                    ) { Text("ЭКСПОРТ", color = Cyan) }
                }
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Application log · private files", color = Muted, fontSize = 10.sp)
                    OutlinedButton(onClick = viewModel::clearApplicationLog, enabled = !state.isLoadingLogs) {
                        Text("Очистить app log", color = Color(0xFFFF9999), fontSize = 9.sp)
                    }
                }
                Text(
                    "Здесь собраны журналы приложения и сетевого ядра. Для расширенной диагностики можно экспортировать их и передать в поддержку.",
                    color = Muted,
                    fontSize = 10.sp,
                    lineHeight = 13.sp,
                )
                Text(state.logcatStatus, color = Cyan, fontSize = 10.sp, lineHeight = 13.sp)
                state.logsRefreshedAt?.let {
                    Text("Обновлено: ${SimpleDateFormat("dd.MM.yyyy HH:mm:ss", Locale.getDefault()).format(Date(it))}", color = Muted, fontSize = 9.sp)
                }
            }
        }
        item { RuntimeLogCard("DROP//OFF APPLICATION", state.appLogText) }
        item { RuntimeLogCard("ARTI / LYREBIRD", state.artiLogText) }
        item { RuntimeLogCard("ANDROID LOGCAT · CURRENT PID", state.logcatText) }
    }
}

@Composable
private fun RuntimeLogCard(title: String, contents: String) {
    FeatureCard {
        SectionLabel(title)
        Text(
            contents.takeLast(20_000),
            color = Muted,
            fontSize = 9.sp,
            lineHeight = 11.sp,
            maxLines = 150,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun DiagnosticsScreen(state: MainUiState, viewModel: MainViewModel) {
    var showEvents by rememberSaveable { mutableStateOf(false) }
    LazyColumn(verticalArrangement = Arrangement.spacedBy(9.dp), modifier = Modifier.fillMaxSize()) {
        item {
            ScreenTitle("Диагностика", "Локальная информация о сетевом стеке")
            FeatureCard {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    SectionLabel("RUNTIME")
                    OutlinedButton(onClick = viewModel::refreshDiagnostics) { Text("↻ Обновить", color = Acid, fontSize = 11.sp) }
                }
                DiagnosticValue("VPN", state.vpn.status.name)
                DiagnosticValue("Xray core", state.xrayVersion)
                DiagnosticValue("Network", state.networkSummary)
                DiagnosticValue("Selected node", state.selectedTag ?: "None")
                DiagnosticValue("DNS", state.dnsSettings.provider.name)
                DiagnosticValue("Per-app mode", state.appRoutingMode.name)
                DiagnosticValue("Tracker protection", if (state.trackerProtection) "Enabled" else "Disabled")
                DiagnosticValue("Proxy chain", if (state.chainTags.isEmpty()) "Single node" else "${state.chainTags.size} hops")
                DiagnosticValue("Tor / Arti", if (state.torSettings.enabled) "${state.torSettings.mode.name} · ephemeral endpoints" else if (state.torRuntimeBundled) "Bundled · stopped" else "Not bundled")
                DiagnosticValue("Arti runtime detail", state.torRuntimeDiagnostic)
                DiagnosticValue("Traffic upload", formatBytes(state.trafficUploadBytes))
                DiagnosticValue("Traffic download", formatBytes(state.trafficDownloadBytes))
                DiagnosticValue("Download rate", "${formatSpeed(state.trafficDownloadBytesPerSecond)}/s")
                DiagnosticValue("Upload rate", "${formatSpeed(state.trafficUploadBytesPerSecond)}/s")
                DiagnosticValue("Connectivity", state.vpn.connectivityStatus.name)
                DiagnosticValue("Proxy probe latency", state.vpn.probeLatencyMs?.let { "$it ms" } ?: "—")
                OutlinedButton(onClick = viewModel::shareDiagnostics, modifier = Modifier.fillMaxWidth()) {
                    Text("Экспорт обезличенного отчёта", color = Cyan, fontSize = 11.sp)
                }
            }
        }
        item {
            FeatureCard {
                SectionLabel("NODE PROBE")
                Text("Проверка выбранного узла", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                Text("Проверка через Observatory: выбранный HTTP/TCP метод проходит через proxy outbound; ICMP/system reachability проверяет адрес сервера напрямую. Во время активного VPN тест узлов заблокирован.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                Button(
                    onClick = viewModel::testSelectedNode,
                    enabled = state.nodes.isNotEmpty() && !state.isTestingLatency &&
                        (state.vpn.status == VpnState.Status.DISCONNECTED),
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.buttonColors(containerColor = Acid, contentColor = Color(0xFF11170C)),
                ) {
                    if (state.isTestingLatency) CircularProgressIndicator(modifier = Modifier.size(15.dp), strokeWidth = 2.dp, color = Color(0xFF11170C))
                    else Text("TEST SELECTED NODE")
                }
                state.lastLatencyMs?.let { Text("Reachable · $it ms", color = Acid, fontSize = 11.sp) }
            }
        }
        item {
            FeatureCard {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                    Column {
                        SectionLabel("EVENT JOURNAL")
                        Text("${state.diagnostics.size} локальных событий", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    }
                    Button(onClick = { showEvents = true }, colors = ButtonDefaults.buttonColors(containerColor = Acid, contentColor = Color(0xFF11170C))) { Text("Открыть журнал") }
                }
                Text("Лента скрыта с основного экрана. Повторяющиеся события доступны в отдельном окне.", color = Muted, fontSize = 10.sp)
            }
        }
    }
    if (showEvents) {
        AlertDialog(onDismissRequest = { showEvents = false }, containerColor = Panel,
            title = { Text("Recent Events · ${state.diagnostics.size}", color = Color.White) },
            text = {
                LazyColumn(Modifier.height(420.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    if (state.diagnostics.isEmpty()) item { Text("Событий пока нет.", color = Muted) }
                    items(state.diagnostics, key = { "${it.timestamp}-${it.title}" }) { event -> DiagnosticEventRow(event) }
                }
            }, confirmButton = { OutlinedButton(onClick = { showEvents = false }) { Text("Закрыть", color = Acid) } })
    }
}

@Composable
private fun DiagnosticValue(label: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 3.dp), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.Top) {
        Text(label, color = Muted, fontSize = 10.sp, modifier = Modifier.weight(0.9f))
        Text(value, color = Color.White, fontSize = 10.sp, modifier = Modifier.weight(1.3f), textAlign = androidx.compose.ui.text.style.TextAlign.End, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun DiagnosticEventRow(event: DiagnosticEvent) {
    Card(colors = CardDefaults.cardColors(containerColor = Panel), shape = RoundedCornerShape(9.dp), border = BorderStroke(1.dp, Border)) {
        Row(Modifier.fillMaxWidth().padding(10.dp), verticalAlignment = Alignment.Top) {
            Box(Modifier.size(7.dp).padding(top = 4.dp).clip(CircleShape).background(if (event.level == "ERROR") Color(0xFFFF7777) else Acid))
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(event.title, color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Medium)
                    Text(event.timeLabel(), color = Muted, fontSize = 9.sp)
                }
                if (event.detail.isNotBlank()) Text(event.detail, color = Muted, fontSize = 9.sp)
            }
        }
    }
}

@Composable
private fun SecurityScreen(state: MainUiState, viewModel: MainViewModel) {
    var pin by rememberSaveable { mutableStateOf("") }
    var wipeDialog by rememberSaveable { mutableStateOf(false) }
    LazyColumn(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxSize()) {
        item {
            ScreenTitle("Защита", "Guard · Panic Wipe · Local secret lifecycle")
            FeatureCard {
                SectionLabel("DROP//OFF GUARD")
                Text(if (state.guardEnabled) "App lock активен" else "Защита приложения PIN-кодом", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                Text("PIN защищает доступ к приложению и блокирует экран, когда приложение уходит в фон. Для защиты самого устройства используй также системную блокировку Android.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                if (state.guardEnabled) {
                    Text("Guard включён. Для смены PIN сначала отключи Guard и задай новый PIN.", color = Cyan, fontSize = 11.sp)
                    OutlinedButton(onClick = viewModel::disableGuard, modifier = Modifier.fillMaxWidth()) { Text("Отключить Guard", color = Acid) }
                    OutlinedButton(onClick = viewModel::lockGuard, modifier = Modifier.fillMaxWidth()) { Text("Заблокировать сейчас", color = Cyan) }
                } else {
                    OutlinedTextField(
                        value = pin,
                        onValueChange = { pin = it.filter(Char::isDigit).take(12) },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        visualTransformation = PasswordVisualTransformation(),
                        label = { Text("Новый PIN · 6–12 цифр") },
                    )
                    Button(onClick = { viewModel.setGuardPin(pin); pin = "" }, enabled = pin.length >= 6, modifier = Modifier.fillMaxWidth(), colors = ButtonDefaults.buttonColors(containerColor = Acid, contentColor = Color(0xFF11170C))) {
                        Text("Включить Guard")
                    }
                }
            }
        }
        item {
            FeatureCard {
                SectionLabel("PANIC WIPE")
                Text("Удаление локальных секретов", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                Text("Остановит соединение и удалит сохранённые в приложении профили, секреты и локальные данные. После этого потребуется заново импортировать подписку.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                Button(onClick = { wipeDialog = true }, modifier = Modifier.fillMaxWidth(), colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF8F302C), contentColor = Color.White)) {
                    Text("PANIC WIPE · Удалить секреты")
                }
            }
        }
        item {
            FeatureCard {
                SectionLabel("LOCAL PRIVACY")
                DiagnosticValue("Arti runtime", if (state.torRuntimeBundled) "Bundled" else "Not bundled")
                DiagnosticValue("Guard", if (state.guardEnabled) "Enabled" else "Disabled")
                DiagnosticValue("Backup", "Disabled")
                DiagnosticValue("Subscription URLs", "Encrypted at rest")
                DiagnosticValue("Diagnostics", "No endpoint / credential export")
            }        }
    }
    if (wipeDialog) {
        AlertDialog(
            onDismissRequest = { wipeDialog = false },            containerColor = Panel,
            title = { Text("Подтвердить Panic Wipe?", color = Color.White) },            text = { Text("Операция остановит соединение и удалит локальные секреты DROP//OFF. Повторный импорт подписки потребуется заново.", color = Muted) },
            confirmButton = {
                Button(onClick = { wipeDialog = false; viewModel.panicWipe() }, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF8F302C), contentColor = Color.White)) { Text("УДАЛИТЬ") }            },
            dismissButton = { OutlinedButton(onClick = { wipeDialog = false }) { Text("Отмена", color = Muted) } },
        )
    }
}

@Composable
private fun GuardLockScreen(error: String?, onUnlock: (String) -> Unit) {
    var pin by rememberSaveable { mutableStateOf("") }
    Surface(modifier = Modifier.fillMaxSize(), color = Background) {
        Column(Modifier.fillMaxSize().padding(28.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            Text("DROP//OFF", color = Acid, fontSize = 24.sp, fontWeight = FontWeight.Black)
            Text("GUARD LOCK", color = Muted, fontSize = 11.sp, letterSpacing = 2.sp)
            Spacer(Modifier.height(20.dp))
            OutlinedTextField(
                value = pin,
                onValueChange = { pin = it.filter(Char::isDigit).take(12) },
                singleLine = true,
                visualTransformation = PasswordVisualTransformation(),
                label = { Text("PIN") },
            )
            error?.let { Text(it, color = Color(0xFFFF7777), fontSize = 11.sp, modifier = Modifier.padding(top = 8.dp)) }
            Button(onClick = { onUnlock(pin); pin = "" }, enabled = pin.length >= 6, modifier = Modifier.fillMaxWidth().padding(top = 12.dp), colors = ButtonDefaults.buttonColors(containerColor = Acid, contentColor = Color(0xFF11170C))) {
                Text("UNLOCK")
            }
        }
    }
}

@Composable
private fun ImportDialog(
    importing: Boolean,
    onDismiss: () -> Unit,
    onPickQr: () -> Unit,
    onSubscription: (String, SubscriptionProvider) -> Unit,
    onLinks: (String) -> Unit,
) {
    var url by rememberSaveable { mutableStateOf("") }
    var shareText by rememberSaveable { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Panel,
        title = { Text("Импорт подключения", color = Color.White, fontWeight = FontWeight.SemiBold) },
        text = {            Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
                Text("Универсальный HTTP subscription parser: автоматически читает узлы и доступные метаданные (трафик, лимит, expiry, update interval).", color = Muted, fontSize = 11.sp, lineHeight = 14.sp)
                OutlinedTextField(value = url, onValueChange = { url = it }, modifier = Modifier.fillMaxWidth(), enabled = !importing, label = { Text("HTTPS subscription URL") }, placeholder = { Text("https://…") }, singleLine = true)
                Text("или вставь share links / Base64 / Xray JSON", color = Muted, fontSize = 10.sp)
                OutlinedTextField(value = shareText, onValueChange = { shareText = it }, modifier = Modifier.fillMaxWidth(), enabled = !importing, minLines = 3, maxLines = 5, placeholder = { Text("vless://…") })
                OutlinedButton(onClick = onPickQr, enabled = !importing, modifier = Modifier.fillMaxWidth()) { Text("Импортировать QR из изображения", color = Cyan, fontSize = 11.sp) }
                if (importing) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CircularProgressIndicator(color = Acid, strokeWidth = 2.dp, modifier = Modifier.size(16.dp))
                    Text("Загрузка и проверка подписки…", color = Muted, fontSize = 11.sp)
                }
            }
        },
        confirmButton = {
            Button(
                onClick = { when { url.trim().isNotBlank() -> onSubscription(url.trim(), SubscriptionProvider.AUTO); shareText.trim().isNotBlank() -> onLinks(shareText.trim()) } },
                enabled = !importing && (url.isNotBlank() || shareText.isNotBlank()),
                colors = ButtonDefaults.buttonColors(containerColor = Acid, contentColor = Color(0xFF11170C)),
            ) { Text(if (importing) "IMPORTING" else "IMPORT") }
        },
        dismissButton = { OutlinedButton(onClick = onDismiss, enabled = !importing) { Text("Отмена", color = Muted) } },
    )
}

@Composable
private fun QrExportDialog(payload: String, onSave: () -> Unit, onShareLink: () -> Unit, onShareImage: () -> Unit, onDismiss: () -> Unit) {
    val bitmap = remember(payload) { runCatching { QrCodeTools.encode(payload) }.getOrNull() }
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Panel,
        title = { Text("QR / Share payload", color = Color.White, fontWeight = FontWeight.SemiBold) },
        text = {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(9.dp)) {
                bitmap?.let { Image(bitmap = it.asImageBitmap(), contentDescription = "DROP OFF node QR", modifier = Modifier.size(230.dp).clip(RoundedCornerShape(10.dp))) }
                    ?: Text("Не удалось сгенерировать QR-код", color = Color(0xFFFF8888))
                Text("QR содержит URL подписки или share link узла. Ссылка может давать доступ к аккаунту и конфигурации — передавай её только доверенным получателям.", color = Muted, fontSize = 10.sp, lineHeight = 14.sp)
                Text("${payload.toByteArray(Charsets.UTF_8).size} bytes", color = Cyan, fontSize = 10.sp)
            }
        },
        confirmButton = { OutlinedButton(onClick = onSave, enabled = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) { Text("Сохранить PNG", color = Acid) } },
        dismissButton = {
            Row {
                OutlinedButton(onClick = onShareLink) { Text("Ссылка", color = Cyan) }
                OutlinedButton(onClick = onShareImage, enabled = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) { Text("QR PNG", color = Cyan) }
                OutlinedButton(onClick = onDismiss) { Text("Закрыть", color = Muted) }
            }
        },
    )
}

@Composable
private fun MetricChip(label: String, value: String, modifier: Modifier = Modifier) {
    Column(
        modifier.clip(RoundedCornerShape(11.dp)).background(PanelRaised).padding(horizontal = 9.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Text(label, color = Muted, fontSize = 9.sp, fontWeight = FontWeight.Bold, maxLines = 1)
        Text(value, color = TextPrimary, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun ScreenTitle(title: String, subtitle: String) {
    Column(Modifier.fillMaxWidth().padding(bottom = 2.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(title, color = Color.White, fontSize = 21.sp, fontWeight = FontWeight.SemiBold)
        Text(subtitle, color = Muted, fontSize = 10.sp)
    }
}

@Composable
private fun FeatureCard(content: @Composable ColumnScope.() -> Unit) {
    Card(colors = CardDefaults.cardColors(containerColor = Panel), shape = RoundedCornerShape(17.dp), border = BorderStroke(1.dp, Border)) {
        Column(Modifier.fillMaxWidth().padding(15.dp), verticalArrangement = Arrangement.spacedBy(9.dp), content = content)
    }
}

@Composable
private fun SectionLabel(value: String) {
    Text(value, color = Acid, fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.1.sp)
}

@Composable
private fun EmptyState(title: String, description: String, onAction: () -> Unit) {
    FeatureCard {
        Text("◎", color = Cyan, fontSize = 28.sp)
        Text(title, color = Color.White, fontWeight = FontWeight.SemiBold)
        Text(description, color = Muted, fontSize = 11.sp, lineHeight = 15.sp)
        OutlinedButton(onClick = onAction) { Text("IMPORT", color = Acid) }
    }
}

@Composable
private fun StatusPill(text: String, active: Boolean, warning: Boolean = false) {
    val background = when { active -> Color(0xFF20331C); warning -> Color(0xFF3A2020); else -> Color(0xFF282D2C) }
    val foreground = when { active -> Acid; warning -> Color(0xFFFF9999); else -> Muted }
    Surface(shape = RoundedCornerShape(6.dp), color = background) {
        Text(text, color = foreground, fontSize = 9.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 8.dp, vertical = 5.dp))
    }
}

@Composable
private fun MessageCard(text: String, isError: Boolean, onDismiss: () -> Unit) {
    var showDetails by rememberSaveable(text) { mutableStateOf(false) }
    Card(
        modifier = Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 5.dp),
        colors = CardDefaults.cardColors(containerColor = if (isError) Color(0xFF301D1D) else Color(0xFF1D2D1D)),
        shape = RoundedCornerShape(10.dp),
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 11.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(if (isError) "Не удалось выполнить операцию" else "Информация", color = if (isError) Color(0xFFFF9999) else Acid, fontSize = 10.sp, fontWeight = FontWeight.Bold)
                Text(text.take(180), color = if (isError) Color(0xFFFFBBBB) else Color.White, fontSize = 11.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (text.length > 180) OutlinedButton(onClick = { showDetails = true }, contentPadding = PaddingValues(0.dp)) { Text("Подробности", color = Cyan, fontSize = 10.sp) }
            }
            Surface(modifier = Modifier.clip(CircleShape).clickable(onClick = onDismiss), color = PanelRaised, shape = CircleShape) { Text("✕", color = Muted, modifier = Modifier.padding(8.dp)) }
        }
    }
    if (showDetails) AlertDialog(
        onDismissRequest = { showDetails = false }, containerColor = Panel,
        title = { Text(if (isError) "Детали ошибки" else "Подробная информация", color = Color.White) },
        text = { Text(text, color = Muted, fontSize = 11.sp, lineHeight = 16.sp) },
        confirmButton = { OutlinedButton(onClick = { showDetails = false }) { Text("Закрыть", color = Acid) } },
    )
}

private fun formatDateTime(epochSeconds: Long): String = SimpleDateFormat("dd.MM.yyyy HH:mm", Locale.getDefault()).format(Date(epochSeconds.coerceIn(0L, 253_402_300_799L) * 1000L))

private fun formatSpeed(bytesPerSecond: Long): String = when {
    bytesPerSecond < 1024L -> "$bytesPerSecond B"
    bytesPerSecond < 1024L * 1024L -> String.format(Locale.getDefault(), "%.1f KB", bytesPerSecond / 1024.0)
    else -> String.format(Locale.getDefault(), "%.2f MB", bytesPerSecond / (1024.0 * 1024.0))
}

private fun formatBytes(value: Long): String {
    if (value < 1024) return "$value B"
    val units = listOf("KB", "MB", "GB", "TB")
    var number = value.toDouble()
    var index = -1
    do { number /= 1024.0; index++ } while (number >= 1024 && index < units.lastIndex)
    return String.format(Locale.getDefault(), "%.1f %s", number, units[index])
}