# DROP//OFF Connect — architecture

**Baseline:** P4.3.0 Runtime Recovery candidate, \`versionCode 20\`, Android application ID \`digital.dropoff.mobile\`. This document describes the current source architecture and CI/release design; it does not certify runtime behavior on physical devices.

## 1. Product scope and platform boundary

DROP//OFF Connect is an Android VPN client combining Android \`VpnService\` as the single owner of the device TUN, Xray through the bundled libXray Android AAR, Tor through the Arti ARM64 executable, Lyrebird as a managed pluggable-transport helper, and a Jetpack Compose UI.

Xray, Arti and Lyrebird are not separate Android VPN applications. The app does not create arbitrary Linux network namespaces or independent kernel network identities. The system VPN indicator and Android VPN notification remain visible to the platform.

## 2. Component view

    Compose UI
      └─ MainActivity / DropOffApp
           └─ MainViewModel
                ├─ SecureStore (AES-GCM / Android Keystore)
                ├─ SubscriptionParser / SubscriptionHttpClient
                ├─ Observatory / node selection
                ├─ routing and Tor policies
                └─ DropOffVpnService
                     ├─ Android VpnService + TUN
                     ├─ Xray via libXray AAR (native runtime in app process)
                     └─ Arti 2.9.0 (ARM64 child executable)
                          └─ Lyrebird 0.10.1 (managed PT helper)

| Area | Responsibility |
|---|---|
| \`MainActivity\`, \`ui/DropOffApp.kt\` | Compose UI, navigation and user interaction |
| \`ui/MainViewModel.kt\` | Profiles, selected node, settings, Observatory and connection commands |
| \`vpn/DropOffVpnService.kt\` | Foreground VPN service, TUN lifecycle and runtime orchestration |
| \`vpn/RuntimeStopCoordinator.kt\` | Bounded Xray/Arti shutdown coordination |
| \`core/LibXrayBridge.kt\`, \`core/XrayConfigFactory.kt\` | libXray integration and Xray configuration |
| \`tor/ArtiRuntime.kt\` | Arti executable lifecycle, SOCKS endpoint and transport integration |
| \`data/SecureStore.kt\` | Local secret storage |
| \`data/SubscriptionParser.kt\`, \`SubscriptionHttpClient.kt\` | Node/subscription import and refresh |
| \`diagnostics/ObservatoryProbeEngine.kt\` | Preflight probes and node measurements |
| \`diagnostics/RuntimeLogStore.kt\` | Bounded local diagnostic log |

## 3. Data and profile model

The app supports individual share links and HTTPS subscription URLs.

- Manually imported share links are stored in a dedicated local profile.
- Each HTTPS subscription has its own group and retains URL, metadata, nodes, refresh timestamp and excluded nodes.
- Import is transactional: parse and validate first, then update only the target group.
- A failed HTTP request or parse must not erase previously stored subscription nodes.
- Re-importing share links merges nodes, drops exact duplicates and resolves tag collisions without replacing unrelated subscription groups.
- Adding a new subscription must not silently switch the currently selected profile.

Sensitive node credentials and subscription URLs are stored through AES-GCM using an Android Keystore-backed key. Android backup and cleartext traffic are disabled in the application configuration. This reduces exposure in ordinary app storage and backups; it does not protect against root access, a compromised OS or runtime instrumentation.

## 4. VPN and proxy runtime

### Connection sequence

1. The ViewModel validates the selected profile/node and prevents conflicting runtime operations.
2. Observatory performs preflight checks and optional node selection.
3. The app generates Xray configuration, including routing, DNS, outbounds and topology-specific dialer relationships.
4. Android starts the foreground \`DropOffVpnService\`.
5. The service establishes the TUN and starts Xray through libXray.
6. For Tor modes, the service starts Arti and, when needed, Lyrebird.
7. Health monitoring starts and the UI receives runtime state after required startup conditions are satisfied.

The exact startup order depends on topology and underlay dependencies.

### Topologies

| Mode | Intended path |
|---|---|
| VLESS / Hysteria2 without Tor | App traffic → TUN → Xray → configured proxy endpoint |
| Tor Direct | App traffic → TUN → Xray routing → Arti → Tor network |
| Proxy → Tor | App traffic → TUN → Xray proxy/chain → Arti SOCKS underlay → Tor network |
| Tor → Proxy | App traffic → TUN → Xray outbound whose dialer uses Arti SOCKS → Tor network → proxy endpoint |

Supported Tor transport modes include direct connectivity, Vanilla Bridge, obfs4, Snowflake and WebTunnel. Lyrebird provides the managed pluggable-transport process for relevant modes.

These are intended routing paths, not proof of correct packet behavior. Each mode requires device-level testing and external packet capture before making no-leak claims.

### Socket protection and underlay

The app must allow its proxy/Tor runtime to reach the underlay without recursively routing transport sockets into the TUN. Xray sockets use Android \`VpnService.protect()\`. Routing policy and process lifecycle must preserve this separation during connect, disconnect, network handover and failure recovery.

### Shutdown and failure recovery

Normal shutdown attempts to stop Xray and Arti independently. The TUN must not be closed while a required runtime component is still known to be active. A failed or unconfirmed stop remains an error state rather than being represented as a clean disconnect.

P4.3.0 includes a bounded emergency-recovery path: Arti can be force-stopped, Xray receives a bounded shutdown attempt, and process termination is the final recovery mechanism for a stuck in-process native runtime. Terminating the application process also closes its TUN descriptor; the UI exits and the user must reopen the app. This is not equivalent to Android Settings' system-level Force stop.

Lyrebird child cleanup, startup rollback and repeated connection after failure still require physical-device acceptance.

## 5. Routing, DNS and Observatory

- \`VpnService.Builder\` configures the TUN and per-app routing.
- ALL, ONLY_SELECTED and EXCLUDE_SELECTED modes have distinct inclusion semantics.
- Advanced routing rules are validated before application.
- Mandatory Tor hops must not silently degrade to direct connection when the required hop fails.
- DNS settings are translated into the Xray routing/runtime configuration.
- Observatory probes nodes before VPN startup and can measure reachability/latency and select a suitable node.
- Observatory must not treat a partially active or uncleaned TUN/runtime as a clean disconnected state.

## 6. Native payload and integrity

The app targets only \`arm64-v8a\`.

| Component | Version | Packaging |
|---|---:|---|
| libXray / Xray-core | v26.11.9 | Bundled Android AAR |
| Arti | 2.9.0 | ARM64 Android PIE executable stored as \`libarti.so\` |
| Lyrebird | 0.10.1 | ARM64 Android PIE executable stored as \`liblyrebird.so\` |

Arti and Lyrebird files are pinned using SHA-256 Git blob identifiers. Gradle checks source binaries and checks that packaged APK entries match the pins. The build also verifies ARM64 ELF headers. The libXray AAR and upstream archive are pinned by SHA-256.

This proves that checked-in and packaged files match project pins. It does not prove upstream source is benign, binaries are reproducible from source or all transitive components have been audited.

## 7. Security controls and explicit limitations

Implemented controls visible in source include AES-GCM local storage backed by Android Keystore; HTTPS-only subscription retrieval with redirect/response constraints; disabled Android backup and cleartext traffic; Xray socket protection through Android VpnService; temporary credentials for Proxy → Tor SOCKS underlay; bounded local diagnostics and best-effort secret redaction; pinned native binary integrity checks; and separation between unsigned Debug CI and production signing.

Known limitations:

- No arbitrary network namespaces or separate kernel UIDs are created.
- The system VPN indicator/notification is not hidden.
- The Arti SOCKS listener is loopback-only, but another app on the same device may be able to discover or access local listeners depending on Android behavior.
- Reserve-then-release port allocation leaves a possible short TOCTOU window before final bind.
- Guard/PIN features are app-level controls, not hardware-backed user authentication.
- Panic Wipe is logical deletion of app sandbox data and Keystore alias; it is not forensic overwriting of flash storage.
- Log redaction is best effort; exported diagnostics require review.
- A configured Tor bridge or transport does not prove successful Tor bootstrap.
- CI, unit tests and VPN CONNECTED state do not prove no traffic leaks.

See [SECURITY_MODEL.md](docs/SECURITY_MODEL.md) and [FAIL_CLOSED_TEST_PLAN.md](docs/FAIL_CLOSED_TEST_PLAN.md).

## 8. Build and CI architecture

### Pull request validation

\`.github/workflows/release-pr-validation.yml\` runs on GitHub-hosted Ubuntu for PRs targeting \`main\`. It validates release-related PowerShell script syntax and assembles a Debug APK. Untrusted PR code is not executed on the persistent Windows runner and receives no production signing secrets.

### Main branch CI

\`.github/workflows/android-ci.yml\` runs on pushes to \`main\` and manual dispatch on \`main\`. It uses the dedicated self-hosted Windows x64 runner and verifies JDK 21 and Android SDK Platform API 37.1, PowerShell script syntax, Gradle unit tests, Debug APK assembly, native source/packaged APK integrity, artifact staging, SHA-256 and build manifest.

The workflow uploads a Debug APK artifact with seven-day retention and stores the five most recent local runner builds. It does not install the APK on a physical device or perform packet capture.

### Production release

The production workflow is \`.github/workflows/android-release.yml\`. It runs only when a \`v*\` tag is pushed. The tag ruleset is active and protects \`refs/tags/v*\` from deletion, updates and non-fast-forward changes.

    Reviewed main commit
      ├─ PR validation
      ├─ main Android CI
      └─ protected tag v<versionName>
           └─ production environment
                ├─ verify tag, main HEAD and Gradle version
                ├─ materialize PKCS12 keystore in RUNNER_TEMP
                ├─ run unit tests and Release build
                ├─ verify native payload inside Release APK
                ├─ verify APK signature with apksigner
                ├─ compare signer certificate SHA-256 pin
                ├─ generate checksum, manifest and source/notices assets
                └─ publish GitHub Release

The workflow uses environment-scoped signing secrets and removes the temporary keystore in an always-run cleanup step. The private key and passwords must never be committed or uploaded as artifacts. The workflow has not yet completed a production-signed release run; first release execution is the operational acceptance test for runner, environment and secret configuration.

## 9. Release signing and versioning

Gradle Release packaging is fail-closed: \`packageRelease\` and \`validateSigningRelease\` require all signing environment variables and an existing keystore file. Debug builds do not require production credentials.

The current candidate has \`versionName = 0.4.0-p4.3.0-runtime-recovery\`. The release tag must be exactly \`v0.4.0-p4.3.0-runtime-recovery\` unless the app version is deliberately updated first.

The signing certificate fingerprint is pinned separately from the keystore and checked against \`apksigner --print-certs\`. Replacing the signing identity breaks normal in-place Android updates for the same package ID. Preserve encrypted offline backups of the PKCS12 keystore and its password.

See [RELEASE_ENGINEERING.md](docs/RELEASE_ENGINEERING.md).

## 10. License and source delivery policy

The root Apache-2.0 license applies only to first-party files whose rights belong to the project. Third-party components retain upstream licenses. Xray-core remains MPL-2.0; libXray's MIT license does not relicense Xray-core.

The release process retains known LICENSE/NOTICE materials and prepares the source archive for the pinned Xray-core commit. SBOM generation, exhaustive transitive license inventory and digest-bound human approval were removed from the default CI/release path. No complete SBOM or full dependency license audit is claimed.

See [THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md).
