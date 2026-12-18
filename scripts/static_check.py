#!/usr/bin/env python3
"""Static source/packaging checks for DROP//OFF Mobile P3.4.2. Not an Android build."""
from pathlib import Path
import hashlib
import re
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
errors = []
checks = []


def check(name, condition, detail=""):
    checks.append((name, bool(condition), detail))
    if not condition:
        errors.append(name + (": " + detail if detail else ""))


def source(rel):
    path = ROOT / rel
    check("source exists: " + rel, path.is_file())
    return path.read_text(encoding="utf-8") if path.is_file() else ""


manifest_text = source("app/src/main/AndroidManifest.xml")
manifest = ET.fromstring(manifest_text) if manifest_text else ET.Element("manifest")
android = "{http://schemas.android.com/apk/res/android}"
perms = {node.attrib.get(android + "name") for node in manifest.findall("uses-permission")}
check("INTERNET permission", "android.permission.INTERNET" in perms)
check("VPN binding permission", any(n.attrib.get(android + "permission") == "android.permission.BIND_VPN_SERVICE" for n in manifest.findall("application/service")))
app = manifest.find("application")
check("backup disabled", app is not None and app.attrib.get(android + "allowBackup") == "false")
check("cleartext disabled", app is not None and app.attrib.get(android + "usesCleartextTraffic") == "false")
check("native libraries extracted for executable Arti runtime", app is not None and app.attrib.get(android + "extractNativeLibs") == "true")
check("broad QUERY_ALL_PACKAGES permission not requested", "android.permission.QUERY_ALL_PACKAGES" not in perms)
queries = manifest.find("queries")
launcher_query = False
if queries is not None:
    for intent in queries.findall("intent"):
        actions = {x.attrib.get(android + "name") for x in intent.findall("action")}
        categories = {x.attrib.get(android + "name") for x in intent.findall("category")}
        launcher_query = launcher_query or (
            "android.intent.action.MAIN" in actions and "android.intent.category.LAUNCHER" in categories
        )
check("launcher-only package visibility declared", launcher_query)

required = [
    "app/src/main/java/digital/dropoff/mobile/MainActivity.kt",
    "app/src/main/java/digital/dropoff/mobile/core/LibXrayBridge.kt",
    "app/src/main/java/digital/dropoff/mobile/core/XrayConfigFactory.kt",
    "app/src/main/java/digital/dropoff/mobile/core/ProxyChainPolicy.kt",
    "app/src/main/java/digital/dropoff/mobile/data/SubscriptionHttpClient.kt",
    "app/src/main/java/digital/dropoff/mobile/data/SubscriptionHeaders.kt",
    "app/src/main/java/digital/dropoff/mobile/data/SubscriptionParser.kt",
    "app/src/main/java/digital/dropoff/mobile/data/SecureStore.kt",
    "app/src/main/java/digital/dropoff/mobile/vpn/DropOffVpnService.kt",
    "app/src/main/java/digital/dropoff/mobile/ui/DropOffApp.kt",
    "app/src/main/java/digital/dropoff/mobile/ui/MainViewModel.kt",
    "app/src/main/java/digital/dropoff/mobile/routing/RoutingSettings.kt",
    "app/src/main/java/digital/dropoff/mobile/routing/AdvancedRoutingPolicy.kt",
    "app/src/main/java/digital/dropoff/mobile/privacy/PrivacySettings.kt",
    "app/src/main/java/digital/dropoff/mobile/qr/QrCodeTools.kt",
    "app/src/main/java/digital/dropoff/mobile/diagnostics/DiagnosticEvent.kt",
    "app/src/main/java/digital/dropoff/mobile/diagnostics/XrayMetricsClient.kt",
    "app/src/main/java/digital/dropoff/mobile/tor/TorSettings.kt",
    "app/src/main/java/digital/dropoff/mobile/tor/ArtiRuntime.kt",
    "app/src/main/java/digital/dropoff/mobile/security/GuardPinPolicy.kt",
    "app/src/main/java/digital/dropoff/mobile/security/GuardLockoutPolicy.kt",
    "app/src/main/java/digital/dropoff/mobile/security/LocalProxySecurityPolicy.kt",
    "app/src/main/java/digital/dropoff/mobile/security/PanicWipeCoordinator.kt",
    "app/src/test/java/digital/dropoff/mobile/data/SubscriptionHeadersTest.kt",
    "app/src/test/java/digital/dropoff/mobile/data/SubscriptionGroupTest.kt",
    "app/src/test/java/digital/dropoff/mobile/routing/AppRoutingPolicyTest.kt",
    "app/src/test/java/digital/dropoff/mobile/routing/VpnPackagePolicyTest.kt",
    "app/src/test/java/digital/dropoff/mobile/routing/AdvancedRoutingPolicyTest.kt",
    "app/src/test/java/digital/dropoff/mobile/privacy/PrivacySettingsTest.kt",
    "app/src/test/java/digital/dropoff/mobile/core/ProxyChainPolicyTest.kt",
    "app/src/test/java/digital/dropoff/mobile/core/TorRoutingFailClosedTest.kt",
    "app/src/test/java/digital/dropoff/mobile/diagnostics/DiagnosticEventTest.kt",
    "app/src/test/java/digital/dropoff/mobile/diagnostics/XrayMetricsParserTest.kt",
    "app/src/test/java/digital/dropoff/mobile/tor/TorBridgePolicyTest.kt",
    "app/src/test/java/digital/dropoff/mobile/security/GuardPinPolicyTest.kt",
    "app/src/test/java/digital/dropoff/mobile/security/GuardLockoutPolicyTest.kt",
    "app/src/test/java/digital/dropoff/mobile/security/LocalProxySecurityPolicyTest.kt",
    "app/src/main/java/digital/dropoff/mobile/data/Models.kt",
]
texts = {rel: source(rel) for rel in required}

app_gradle = source("app/build.gradle.kts")
root_gradle = source("build.gradle.kts")
properties = source("gradle.properties")
bridge = texts[required[1]]
config = texts[required[2]]
http = texts[required[4]]
service = texts[required[8]]
viewmodel = texts[required[10]]
routing_settings = texts[required[11]]
advanced = texts[required[12]]
privacy = texts[required[13]]
qr = texts[required[14]]
diagnostics = texts[required[15]]
metrics = texts[required[16]]
tor_settings = texts[required[17]]
arti_runtime = texts[required[18]]
guard_pin = texts[required[19]]
guard_lockout = texts[required[20]]
proxy_security = texts["app/src/main/java/digital/dropoff/mobile/security/LocalProxySecurityPolicy.kt"]
panic = texts[required[22]]

check("libXray v26.11.9 pinned", 'val libXrayVersion = "v26.11.9"' in app_gradle)
sha = re.search(r'libXrayZipSha256\s*=\s*"([0-9a-f]{64})"', app_gradle)
check("libXray SHA-256 pin", sha is not None)
aar_path = ROOT / "app/libs/libXray.aar"
check("bundled libXray AAR exists", aar_path.is_file())
check("bundled libXray AAR matches pinned SHA-256", aar_path.is_file() and hashlib.sha256(aar_path.read_bytes()).hexdigest() == "4ddb0608ffee6e642ab9cda056c37df0b420a6b1e2be7292de33a1a3f3ca7a9a")
check("libXray API v3", '"apiVersion", 3' in bridge)
check("TUN fd passed in Xray env", '"xray.tun.fd"' in bridge)
check("Xray TUN inbound", '"protocol", "tun"' in config)
check("no insecure TLS override", "TrustAll" not in http and "HostnameVerifier" not in http)
check("HTTPS-only subscriptions", '"https"' in http and "HttpsURLConnection" in http)
check("16 MiB response cap", "16 * 1024 * 1024" in http)
check("Remnawave HWID header", '"x-hwid"' in http)
check("3x-ui usage header parser", "subscription-userinfo" in texts[required[5]])
check("P0 network test plan", (ROOT / "docs/NETWORK_TEST_PLAN.md").is_file())
check("P1 device acceptance plan", (ROOT / "docs/P1_ACCEPTANCE_PLAN.md").is_file())
check("P2 device acceptance plan", (ROOT / "docs/P2_ACCEPTANCE_PLAN.md").is_file())
check("P3.1 network state policy", (ROOT / "app/src/main/java/digital/dropoff/mobile/vpn/NetworkStatePolicy.kt").is_file())
check("P3.1 network state policy tests", (ROOT / "app/src/test/java/digital/dropoff/mobile/vpn/NetworkStatePolicyTest.kt").is_file())
check("VPN service tracks default network and sets underlying network", "registerDefaultNetworkCallback(callback)" in service and "setUnderlyingNetworks(arrayOf(network))" in service)
check("VPN service clears lost underlay without stale-network race", "currentUnderlyingNetwork == network" in service and "setUnderlyingNetworks(emptyArray())" in service)
check("VPN service unregisters network callback on lifecycle cleanup", "unregisterNetworkCallback(callback)" in service and service.count("stopNetworkMonitor()") >= 4)

wrapper_props = source("gradle/wrapper/gradle-wrapper.properties")
source("gradlew")
source("gradlew.bat")
bootstrap = source("scripts/bootstrap-gradle.ps1")
check("Pinned Gradle distribution", "gradle-9.9.4-bin.zip" in wrapper_props)
check("Gradle distribution checksum", "distributionSha256Sum=b2e9488498a2495d12f499d55c9a16fc48b1961ef051d384e13276e333de9f9b" in wrapper_props)
check("AGP 9.5 pinned", 'id("com.android.application") version "9.5.0"' in root_gradle)
check("legacy Kotlin Android plugin removed", "org.jetbrains.kotlin.android" not in root_gradle and "org.jetbrains.kotlin.android" not in app_gradle)
check("AGP built-in Kotlin enabled", "android.builtInKotlin=true" in properties)
check("Compose compiler plugin retained", "org.jetbrains.kotlin.plugin.compose" in root_gradle and "org.jetbrains.kotlin.plugin.compose" in app_gradle)
check("FeatureCard slot uses ColumnScope receiver", "import androidx.compose.foundation.layout.ColumnScope" in texts[required[9]] and "content: @Composable ColumnScope.() -> Unit" in texts[required[9]])
check("P3.4.2 UI hotfix app version bumped", "versionCode = 14" in app_gradle and 'versionName = "0.4.0-p3.4.2-uri-handler-fix"' in app_gradle)
routing_screen_match = re.search(r"@Composable\s+private fun RoutingScreen\([^)]*\)\s*\{(.*?)(?=\n@Composable|\Z)", texts[required[9]], re.S)
check("RoutingScreen obtains its own Compose UriHandler", routing_screen_match is not None and "val uriHandler = LocalUriHandler.current" in routing_screen_match.group(1))
check("Compose compileSdk minor API 37.1", "minorApiLevel = 1" in app_gradle and "version = release(37)" in app_gradle)
check("targetSdk remains independent at 36", "targetSdk = 36" in app_gradle)
check("Gradle task uses register API", 'val fetchLibXray = tasks.register("fetchLibXray")' in app_gradle and "tasks.registering" not in app_gradle)
check("PowerShell Gradle version extraction is explicit", "$DistributionMatch.Groups['version'].Value" in bootstrap)
check("PowerShell Gradle install path matches archive layout", "Join-Path $InstallDir 'bin/gradle.bat'" in bootstrap and "Join-Path $Extracted 'bin/gradle.bat'" in bootstrap)
check("POSIX Gradle install path matches archive layout", 'GRADLE_BIN="$INSTALL_DIR/bin/gradle"' in texts.get("gradlew", source("gradlew")))

check("per-app routing has three modes", all(token in routing_settings for token in ["ALL", "ONLY_SELECTED", "EXCLUDE_SELECTED"]))
check("allowlist/denylist mutually exclusive in policy", "allowed.isEmpty() || disallowed.isEmpty()" in routing_settings)
check("ALL mode excludes app owner from TUN", "VpnPackagePolicy(disallowed = setOf(ownerPackage))" in routing_settings)
check("ONLY_SELECTED mode uses only allowlist", "VpnPackagePolicy(allowed = clean.toSet())" in routing_settings)
check("EXCLUDE_SELECTED mode denies selected plus owner", "VpnPackagePolicy(disallowed = (clean + ownerPackage).toSet())" in routing_settings)
check("VPN service consumes centralized package policy", "VpnPackagePolicyFactory.create(mode, packageNames, packageName)" in service)
check("empty ONLY_SELECTED set rejected", "require(clean.isNotEmpty())" in routing_settings and "policy.allowed.any" in service)
check("package rules persisted in SecureStore", "KEY_SELECTED_PACKAGES" in viewmodel and "persistPackages" in viewmodel)

check("DNS presets use official HTTPS endpoints", all(url in privacy for url in ["https://1.1.1.1/dns-query", "https://dns.google/dns-query", "https://dns.quad9.net/dns-query"]))
check("Google and Quad9 resolver hostname pins", 'put("full:dns.google", "8.8.8.8")' in config and 'put("full:dns.quad9.net", "9.9.9.9")' in config)
check("custom DoH enforces HTTPS and IP literal", 'uri.scheme?.equals("https", true)' in privacy and "isIpLiteral(uri.host!!)" in privacy)
check("custom DoH rejects scoped IPv6", "'%' in host" in privacy)
check("TUN DNS inbound present", "10.77.0.2" in config and '"outboundTag", dnsTag' in config)
check("A/AAAA hijack policy present", '"action", "hijack"' in config and '"qType", "1,28"' in config)
check("built-in Xray DNS query route explicit", '"tag", dnsQueryTag' in config and '"inboundTag", JSONArray().put(dnsQueryTag)' in config)
check("tracker mappings return REFUSED", '"domain:$domain", "#5"' in config)
check("tracker sniffed traffic uses blackhole", '"protocol", "blackhole"' in config and '"outboundTag", blockTag' in config)
check("proxy chains use current dialerProxy field", 'sockopt.put("dialerProxy", previousHop)' in config)
check("proxy chain limited to three hops", "const val MAX_HOPS = 3" in texts[required[3]])

check("QR ZXing dependency", 'com.google.zxing:core:3.5.4' in app_gradle)
check("QR payload/image caps", "MAX_QR_PAYLOAD_BYTES = 2600" in qr and "MAX_IMAGE_BYTES = 24 * 1024 * 1024" in qr and "readBounded" in qr)
check("diagnostic event export omits raw detail", "fun toReportLine()" in diagnostics and "event.toReportLine()" in viewmodel)
check("diagnostic event list capped", "MAX_DIAGNOSTIC_EVENTS = 100" in viewmodel)
check("metrics endpoint loopback-only", '127.0.0.1:$targetPort/debug/vars' in metrics and "Proxy.NO_PROXY" in metrics)
check("metrics endpoint is session-rotated and disabled on stop", "fun setPort(value: Int)" in metrics and "if (targetPort !in 1024..65535) return null" in metrics and "metricsClient.setPort(0)" in viewmodel)
check("metrics listener port is injected per VPN session", "metricsPort = sessionSecurity.metricsPort" in viewmodel and '127.0.0.1:$metricsPort' in config)
check("Xray metrics default port is not fixed", "METRICS_PORT" not in config and "LocalProxySecurityPolicy.allocateLoopbackPort(setOf(torSocksPort, torUnderlayPort))" in config)
check("Xray metrics default port has a regression test", "defaultMetricsPortIsEphemeralAndAvoidsTorEndpoints" in source("app/src/test/java/digital/dropoff/mobile/core/TorRoutingFailClosedTest.kt"))
check("metrics listener port cannot collide with Tor endpoints", "metricsPort != torSocksPort" in config and "metricsPort != torUnderlayPort" in config and "metricsPortMustNotCollideWithTorOrUnderlay" in source("app/src/test/java/digital/dropoff/mobile/core/TorRoutingFailClosedTest.kt"))
check("metrics port avoids local Tor/underlay ports", "setOf(torPort, underlayPort)" in viewmodel and "LocalProxySecurityPolicy.allocateLoopbackPort" in viewmodel)
check("metrics HTTP body capped at 1 MiB", "MAX_BODY_BYTES = 1_048_576" in metrics)

check("subscription parser reads refill and web page headers", "subscription-refill-date" in source("app/src/main/java/digital/dropoff/mobile/data/SubscriptionHeaders.kt") and "profile-web-page-url" in source("app/src/main/java/digital/dropoff/mobile/data/SubscriptionHeaders.kt"))
check("subscription metadata persists refill and web page fields", "refillAtEpochSeconds" in source("app/src/main/java/digital/dropoff/mobile/data/Models.kt") and "webPageUrl" in source("app/src/main/java/digital/dropoff/mobile/data/Models.kt"))
check("connectivity probe binds underlay and authenticates Xray SOCKS egress", "network.openConnection(it)" in source("app/src/main/java/digital/dropoff/mobile/diagnostics/ConnectivityHealthProbe.kt") and "probeViaSocks" in source("app/src/main/java/digital/dropoff/mobile/diagnostics/ConnectivityHealthProbe.kt") and "0x05, 0x01, 0x02" in source("app/src/main/java/digital/dropoff/mobile/diagnostics/ConnectivityHealthProbe.kt"))
check("connectivity health runs in foreground VPN service every 60 seconds", "delay(60_000)" in service and "connectivityProbe.check(networkAtStart, credentials)" in service)
check("live traffic rate uses monotonic counter deltas", "TrafficRatePolicy.calculate" in viewmodel and "SystemClock.elapsedRealtime()" in viewmodel)
check("traffic-rate unit tests exist", (ROOT / "app/src/test/java/digital/dropoff/mobile/diagnostics/TrafficRatePolicyTest.kt").is_file())
check("long errors are truncated with expandable details", "text.take(180)" in source("app/src/main/java/digital/dropoff/mobile/ui/DropOffApp.kt") and "Детали ошибки" in source("app/src/main/java/digital/dropoff/mobile/ui/DropOffApp.kt"))

check("metrics count actual Xray TUN inbound expvar shape", "stats.inbound.dropoff-tun." in metrics and "normalized.endsWith(\".uplink\")" in metrics and "normalized.endsWith(\".downlink\")" in metrics)

check("Arti runtime fails closed when absent", "!file.isFile" in arti_runtime and "!file.canExecute()" in arti_runtime and "validateElf(binary)" in arti_runtime)
check("Arti runtime executes from nativeLibraryDir without app-data copy", "nativeLibraryDir" in arti_runtime and "URL(" not in arti_runtime and "Download" not in arti_runtime and "Copying it to no_backup" in arti_runtime)
check("Arti runtime injects HOME/XDG env in both child processes", all(x in arti_runtime for x in ["HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_RUNTIME_DIR", "TMPDIR"]) and arti_runtime.count("environment().putAll(artiEnvironment)") == 2)
check("Arti runtime removes legacy noexec copies", 'File(root, "arti")' in arti_runtime and 'File(root, "arti.new")' in arti_runtime and 'it.delete()' in arti_runtime)
check("Arti SOCKS listener binds explicit loopback and disables DNS listener", "socks_listen" in tor_settings and "127.0.0.1:$socksPort" in tor_settings and "dns_listen = 0" in tor_settings)
check("Arti child process SOCKS5 handshake and TCP egress validated", "checkSocksReady" in arti_runtime and "checkSocksEgress" in arti_runtime and "0x05, 0x01, 0x00" in arti_runtime)
check("Arti CLI uses only documented proxy flags", '"proxy", "-l", "warn"' in arti_runtime and '"-p"' not in arti_runtime)
check("Arti executable is extracted and protected from stripping", 'android:extractNativeLibs="true"' in manifest_text and 'useLegacyPackaging = true' in app_gradle and 'keepDebugSymbols += setOf("**/libarti.so", "**/liblyrebird.so")' in app_gradle)
check("Arti process stop waits/checks termination", "destroyForcibly()" in arti_runtime and "check(!child.isAlive)" in arti_runtime)
check("Arti TOML disables sensitive logging", "log_sensitive_information = false" in tor_settings)
check("Arti TOML disables root/debug", "allow_running_as_root = false" in tor_settings and "permit_debugging = false" in tor_settings)
check("Tor bridge parser validates transport-specific formats", all(x in tor_settings for x in ["TorTransportMode.OBFS4", "TorTransportMode.SNOWFLAKE", "TorTransportMode.WEBTUNNEL", "FINGERPRINT", "validateHttpsUrl"]))
check("Vanilla and obfs4 reject hostnames while WebTunnel accepts hostnames", "allowHostname = expected == TorTransportMode.WEBTUNNEL" in tor_settings and "hostname запрещён" in tor_settings)
check("Arti bridge input bounded", "MAX_BRIDGES = 32" in tor_settings and "MAX_INPUT_CHARS = 8_192" in tor_settings)
check("Tor supports direct, proxy-underlay and proxy-over-Tor topologies", all(x in config for x in ["TorConnectionMode.TOR_DIRECT", "TorConnectionMode.PROXY_TO_TOR", "TorConnectionMode.TOR_TO_PROXY"]) and "dropoff-arti-underlay" in config and "applyDialerProxy(outbound, torTag)" in config)
check("Subscription groups are persisted in encrypted SecureStore", "KEY_GROUPS" in viewmodel and "persistSubscriptionGroups" in viewmodel and "SubscriptionGroup" in texts.get("app/src/main/java/digital/dropoff/mobile/data/Models.kt", ""))
check("Subscription group supports copy, URL edit, link share and QR", all(x in viewmodel for x in ["copySubscriptionUrl", "changeSubscriptionUrl", "shareSubscriptionLink", "shareSubscriptionQr"]))
check("Per-node deletion survives refresh and can be restored", "excludedNodeTags" in texts.get("app/src/main/java/digital/dropoff/mobile/data/Models.kt", "") and "restoreDeletedNodes" in viewmodel)
check("Recent Events is a dialog rather than an endless diagnostics list", "showEvents" in texts.get("app/src/main/java/digital/dropoff/mobile/ui/DropOffApp.kt", "") and "Recent Events" in texts.get("app/src/main/java/digital/dropoff/mobile/ui/DropOffApp.kt", ""))
check("Advanced Routing live validation present", "AdvancedRoutingPolicy.parse(state.advancedRoutingText" in texts.get("app/src/main/java/digital/dropoff/mobile/ui/DropOffApp.kt", ""))
check("Connection state glyph and launcher icon are custom", "ConnectionGlyph(active = connected)" in texts.get("app/src/main/java/digital/dropoff/mobile/ui/DropOffApp.kt", "") and "@drawable/ic_dropoff_launcher" in manifest_text)
check("Arti build pins 2.9.0", "$ArtiVersion = '2.9.0'" in source("scripts/build-arti-android.ps1"))
arti_build = (ROOT / "scripts/build-arti-android.ps1").read_text(encoding="utf-8")
check("Arti build targets Android AArch64", "$Target = 'aarch64-linux-android'" in arti_build)
check("Arti build enables pt-client in pinned feature set", "tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite" in arti_build)
check("Arti build enforces 16 KiB ELF pages", "max-page-size=16384" in arti_build)
check("Arti build checks ELF class/machine/interpreter", "ELF64" in arti_build and "AArch64" in arti_build and "/system/bin/linker64" in arti_build)
check("Arti output packaged to jniLibs arm64", "jniLibs\\arm64-v8a" in arti_build and "libarti.so" in arti_build)

check("Guard PBKDF2-HMAC-SHA256 policy", "PBKDF2WithHmacSHA256" in guard_pin and "ITERATIONS = 210_000" in guard_pin)
check("Guard uses 16-byte salt", "ByteArray(16)" in guard_pin)
check("Guard compares verifier in constant time", "MessageDigest.isEqual" in guard_pin)
check("Guard lockout persists through encrypted store", "KEY_GUARD_LOCKOUT" in viewmodel and "persistGuardLockout(guardLockout)" in viewmodel)
check("Guard exponential lockout policy and 8-minute cap", "FAILURE_THRESHOLD = 5" in guard_lockout and "MAX_DELAY_MS = 480_000L" in guard_lockout)
check("Panic wipe clears Keystore key and encrypted preferences", "wipeAndDeleteKey()" in panic and "deleteEntry(alias)" in texts[required[7]])
check("Panic wipe checks deletion results", "check(directory.deleteRecursively())" in panic and "check(!prefsFile.exists())" in panic)
check("Panic wipe explicitly logical not forensic", "not a forensic overwrite" in panic.lower())
check("Panic wipe stops network components before deletion", "stopFailures.isEmpty()" in service and "arti.wipe()" in service)
check("VPN lifecycle serialized by mutex", "private val lifecycleMutex = Mutex()" in service and "lifecycleMutex.withLock" in service)
check("stale connect requests cannot restart after stop", "lifecycleGeneration" in service and "requestGeneration != lifecycleGeneration.get()" in service)
check("Panic Wipe blocks new connect requests", "panicWipeRequested.set(true)" in service and "panicWipeRequested.get()" in service)
check("Panic Wipe session re-arms only after successful fresh import", viewmodel.count("panicWipeCompleted = false") >= 2 and "persistSuccessfulImport(url, provider" in viewmodel and "secureStore.putString(KEY_NODES" in viewmodel)

check("local proxy credentials use SecureRandom and URL-safe tokens", "SecureRandom()" in proxy_security and "Base64.getUrlEncoder().withoutPadding()" in proxy_security)
check("local proxy credentials are rotated per connect attempt", "LocalProxySecurityPolicy.createSession" in viewmodel and "underlayCredentials" in viewmodel and "KEY_TOR_SETTINGS" not in proxy_security)
check("runtime listener ports are not persisted", '"socksPort"' not in viewmodel[viewmodel.find("private fun persistTorSettings"):viewmodel.find("private fun persistPackages")] and '"underlaySocksPort"' not in viewmodel[viewmodel.find("private fun persistTorSettings"):viewmodel.find("private fun persistPackages")])
check("proxy-underlay credentials are redacted", "credentials=<redacted>" in proxy_security and "override fun toString()" in proxy_security)
check("health probe inbound is routed to selected exit outbound", "HEALTH_PROBE_TAG" in config and '"outboundTag", selectedExitTag' in config)
check("health probe credentials are generated per VPN session", "LocalProxySecurityPolicy.createSession(setOf(torPort, underlayPort, metricsPort))" in viewmodel and "EXTRA_HEALTH_PROBE_PASSWORD" in viewmodel)
check("Proxy → Tor Xray inbound requires password auth", 'put("auth", "password")' in config and 'put("users", JSONArray()' in config and 'put("listen", "127.0.0.1")' in config)
check("Proxy → Tor fails closed without ephemeral credentials", "requireNotNull(torUnderlayCredentials)" in config and "LocalProxyCredentials" in config)
check("Arti underlay requires authenticated loopback URI without TOML persistence", "outboundProxyUri" in arti_runtime and "authenticated Xray SOCKS underlay" in arti_runtime and "validateOutboundProxyUri" in arti_runtime and "match.groupValues[3]" in tor_settings and "outbound_proxy" not in tor_settings)
check("Arti receives session credentials through process-local CLI override", 'command += listOf("-o", "channel.outbound_proxy' in arti_runtime and 'toArtiToml(stateDir.absolutePath, cacheDir.absolutePath, ptBinary?.absolutePath)' in arti_runtime)
check("session credentials are passed only to explicit protected VPN service", "EXTRA_TOR_UNDERLAY_USER" in viewmodel and "EXTRA_TOR_UNDERLAY_PASSWORD" in viewmodel and "android.permission.BIND_VPN_SERVICE" in manifest_text)
check("health probe SOCKS inbound is loopback-only and authenticated", "HEALTH_PROBE_TAG" in config and 'put("listen", "127.0.0.1")' in config and 'put("auth", "password")' in config)
check("VPN service does not enable allowBypass", "allowBypass()" not in service)
check("LocalProxySecurityPolicy unit test exists", (ROOT / "app/src/test/java/digital/dropoff/mobile/security/LocalProxySecurityPolicyTest.kt").is_file())
check("local security hardening guide exists", (ROOT / "docs/LOCAL_SECURITY_HARDENING.md").is_file())

release_script = source("scripts/release.ps1")
check("release signing variables are required", all(v in release_script for v in ["DROP_OFF_KEYSTORE", "DROP_OFF_KEYSTORE_PASSWORD", "DROP_OFF_KEY_ALIAS", "DROP_OFF_KEY_PASSWORD"]))
check("release script requires Arti and Lyrebird with native feature metadata", all(x in release_script for x in ["libarti.so", "liblyrebird.so", "pt-client", "lyrebird=0\\.10\\.1"]))
check("release script runs JUnit with rerun", "testDebugUnitTest" in release_script and "--rerun-tasks" in release_script)
check("release script rejects zero tests and failures", "$tests -lt 1" in release_script and "$failures -ne 0" in release_script and "$errors -ne 0" in release_script)
check("release script verifies signed APK", "apksigner verify" in release_script)
check("release script generates SHA-256 sidecar", "Get-FileHash $apk -Algorithm SHA256" in release_script and ".sha256" in release_script)
check("release script has no test bypass", "SkipTests" not in release_script and "skip-tests" not in release_script)

for rel in [
    "docs/ARCHITECTURE.md", "docs/ARTI_ANDROID.md", "docs/BUILD_STATUS.md",
    "docs/SECURITY_MODEL.md", "docs/LOCAL_SECURITY_HARDENING.md", "docs/THIRD_PARTY_NOTICES.md", "docs/P2_ACCEPTANCE_PLAN.md",
    "docs/P2_CHANGELOG.md", "docs/P3_NETWORK_STATE.md", "docs/P3_1_1_CONNECTIVITY_SUBSCRIPTION_UX.md", "docs/P3_2_UI_REDESIGN.md", "docs/P3_3_OBSERVATORY.md", "docs/P3_4_TOR_TRANSPORTS.md", "docs/P3_4_1_BUILD_FETCH_FIX.md", "docs/P3_4_2_URIHANDLER_HOTFIX.md", "docs/RELEASE_ENGINEERING.md", "README_RU.md",
]:
    check("Project documentation exists: " + rel, (ROOT / rel).is_file())
readme = (ROOT / "README_RU.md").read_text(encoding="utf-8")
status = (ROOT / "docs/BUILD_STATUS.md").read_text(encoding="utf-8")
ui = source("app/src/main/java/digital/dropoff/mobile/ui/DropOffApp.kt")
check("P3.2 primary navigation has four destinations", all(x in ui for x in ["Главная", "Observe", "Подключения", "Ещё"]))
models = source("app/src/main/java/digital/dropoff/mobile/diagnostics/ObservatoryModels.kt")
probe_engine = source("app/src/main/java/digital/dropoff/mobile/diagnostics/ObservatoryProbeEngine.kt")
probe_tests = source("app/src/test/java/digital/dropoff/mobile/diagnostics/ObservatorySelectionPolicyTest.kt")
viewmodel_current = source("app/src/main/java/digital/dropoff/mobile/ui/MainViewModel.kt")
check("P3.3 four selectable ping methods", all(x in models for x in ["HTTP_GET", "HTTP_HEAD", "TCP_CONNECT", "ICMP_ECHO"]))
check("P3.3 HTTP and TCP probes use per-outbound SOCKS routing", all(x in probe_engine for x in ["127.0.0.1", "dropoff-observatory-", "probeViaOutbound", "requireSocksConnectReply"]))
check("P3.3 loopback probe authentication uses ephemeral credentials", "LocalProxySecurityPolicy.createSession" in probe_engine and '"auth", "password"' in probe_engine)
check("P3.3 ICMP is explicitly direct-host reachability", "isReachable(ICMP_TIMEOUT_MS)" in probe_engine and "DIRECT HOST" in models)
check("P3.3 probe rounds and selection policies are implemented", all(x in models for x in ['AUTO("Auto"', 'LESS_PING("Less Ping"', 'STABILITY("Stability"', "successRatePercent >= 60"]))
check("P3.3 Observatory connection selector is on Home", "ObservatoryModeSelector(state.observatoryMode, onModeChange, enabled = !state.isTestingLatency)" in ui and '"CONNECTION MODE"' in ui)
check("P3.3 pre-connect Smart Select blocks active scans", "prepareConnection(onConnect)" in ui and "Дождись завершения Observatory scan" in viewmodel_current)
check("P3.3 per-node and all-node/profile ping actions exist", all(x in ui for x in ["PING ALL NODES", "PING ALL PROFILES", "onPing = { viewModel.testNode", "onTestAll = viewModel::testAllCurrentNodes"]))
check("P3.3 Observatory policy unit tests exist", "stabilityPrioritizesPacketLossThenJitterThenLatency" in probe_tests and "manualModeNeverReplacesTheUserSelection" in probe_tests)
check("P3.2 settings hub preserves routing, chain, diagnostics and security", all(x in ui for x in ["RoutingScreen(state, viewModel)", "ChainScreen(state, viewModel)", "DiagnosticsScreen(state, viewModel)", "SecurityScreen(state, viewModel)"]))
check("P3.4 one-command build helper includes native build tasks", (ROOT / "scripts/build-ui.ps1").is_file() and "build-arti-android.ps1" in (ROOT / "scripts/build-ui.ps1").read_text(encoding="utf-8") and "build-pt-android.ps1" in (ROOT / "scripts/build-ui.ps1").read_text(encoding="utf-8"))
pt_build = source("scripts/build-pt-android.ps1")
check("Lyrebird build pins official release tag", "0.10.1" in pt_build and "gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird.git" in pt_build)
check("Lyrebird build pins Go archive SHA-256", "f26081f438319757f8a1b46d7d0b2c5ec7583d4038e485e0aa725cfde7885fff" in pt_build)
check("Lyrebird source fetch retries Git clone over HTTP/1.1", all(x in pt_build for x in ["attempt = 1; $attempt -le 3", "http.version=HTTP/1.1", "--single-branch"]))
check("Lyrebird source fetch falls back to official versioned archive", all(x in pt_build for x in ["/-/archive/$LyrebirdVersion/lyrebird-$LyrebirdVersion.zip", "Expand-Archive", "LYREBIRD_SOURCE_ARCHIVE"]))
check("Lyrebird source fallback validates expected source tree before building", all(x in pt_build for x in ["cmd\\lyrebird", "go.mod", "sourceMarkerText", "refusing to build an unverified source tree"]))
check("Lyrebird source provenance distinguishes official and operator-supplied archives", all(x in pt_build for x in ["tor-project-tag=$LyrebirdVersion", "operator-supplied-archive-tag=$LyrebirdVersion"]))
check("Lyrebird build cross-compiles Android ARM64 PIE", "GOOS = 'android'" in pt_build and "GOARCH = 'arm64'" in pt_build and "-buildmode=pie" in pt_build)
check("Lyrebird build enables CGO and invokes clang.exe with Android target flags", "CGO_ENABLED = '1'" in source("scripts/build-pt-android.ps1") and "$env:CC = $linker" in source("scripts/build-pt-android.ps1") and "clang.exe" in source("scripts/build-pt-android.ps1") and "--target=aarch64-linux-android28" in source("scripts/build-pt-android.ps1"))
check("P3.4 build helper rebuilds native outputs when compiler metadata is stale", "cgo=enabled" in source("scripts/build-ui.ps1") and "compiler=ndk-clang\\.exe-target-api28" in source("scripts/build-ui.ps1") and "compiler=ndk-clang.exe-target-api28" in source("scripts/build-arti-android.ps1") and "compiler=ndk-clang.exe-target-api28" in source("scripts/build-pt-android.ps1"))
check("Lyrebird build uses direct clang.exe instead of Windows batch wrapper", "clang.exe" in pt_build and "--target=aarch64-linux-android28" in pt_build and "aarch64-linux-android28-clang.cmd" not in pt_build)
check("Lyrebird build validates AArch64 linker and page alignment", all(x in pt_build for x in ["ELF64", "AArch64", "/system/bin/linker64", "16384"]))
check("Arti managed PT config registers Lyrebird protocols", all(x in tor_settings for x in ["[[bridges.transports]]", r"protocols = [\"obfs4\", \"snowflake\", \"webtunnel\"]", "lyrebirdPath"]))
check("Proxy → Tor uses process-local outbound proxy for PT bridge sockets", "channel.outbound_proxy" in arti_runtime and 'artiEnvironment["TOR_PT_PROXY"]' not in arti_runtime)
check("P3.4 bridge policy tests cover all PT types", all(x in source("app/src/test/java/digital/dropoff/mobile/tor/TorBridgePolicyTest.kt") for x in ["acceptsObfs4BridgeWithRequiredParameters", "acceptsWebTunnelBridgeHostnameAndHttpsEndpoint", "acceptsSnowflakeParametersAndRejectsMismatchedFingerprint"]))
check("README documents packaged Arti executable", "libarti.so" in readme and "nativeLibraryDir" in readme and "noBackupFilesDir" in readme)
check("README documents local PT helper and remaining manual bridge retrieval", "liblyrebird.so" in readme and "BridgeDB" in readme and "автоматическое получение" in readme.lower())
check("README does not claim P2 tested", "не выполнялись" in readme)
check("build status records P3.4 validation limits and historical acceptance", "NOT RUN" in status and "0.4.0-p3.4.2-uri-handler-fix" in status and "P3.1.1" in status)
check("third-party notice states transitive license report needed", "transitive" in (ROOT / "docs/THIRD_PARTY_NOTICES.md").read_text(encoding="utf-8").lower())

for name, passed, detail in checks:
    print(f"[{ 'PASS' if passed else 'FAIL' }] {name}" + (f" — {detail}" if detail else ""))
print(f"\n{len(checks)-len(errors)}/{len(checks)} checks passed")
if errors:
    print("\nErrors:\n- " + "\n- ".join(errors))
    sys.exit(1)
