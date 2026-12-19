# P2 acceptance plan

Run this after the P2 source ZIP has been extracted and Arti has been built for the target device.

## 1. Source and build gates

- [ ] `python scripts/static_check.py` passes.
- [ ] `scripts/build-arti-android.ps1` produces an ELF64 AArch64 executable using `/system/bin/linker64`.
- [ ] `app/src/main/jniLibs/arm64-v8a/libarti.so` exists and is executable after APK installation.
- [ ] `./gradlew :app:testDebugUnitTest --rerun-tasks --console=plain` passes with non-zero tests, zero failures and zero errors.
- [ ] `./gradlew :app:assembleDebug --console=plain` succeeds.
- [x] User reports successful functional installation and testing of P2.2 on their Android device. Tor was tested in `Proxy → Tor` because direct Tor and ordinary bridges were unavailable in the user's network environment.
- [ ] Formal release build/JUnit and exhaustive leak/transition acceptance remain separate verification tasks; user functional acceptance is not a claim that every matrix item passed.

## 2. Arti runtime

- [ ] With Tor disabled, ordinary Xray node connection is unchanged from P1.
- [ ] Tor cannot be enabled if `libarti.so` is absent or is not ELF64/AArch64.
- [x] Runtime launches `libarti.so` directly from APK-extracted `nativeLibraryDir`; it does not copy the executable into app-private storage. Private HOME/XDG directories use mode `0700`, and config/log files use `0600`.
- [ ] With binary present, Arti process starts, local SOCKS5 no-auth handshake passes and SOCKS CONNECT to `example.com:80` succeeds before VPN reports connected.
- [ ] Arti log contains no configured sensitive endpoint logging at `info` or higher.
- [ ] Capture device underlay and VPN TUN independently; confirm Arti bootstrap is visible only on the documented underlay and target application egress exits through Tor.
- [ ] A vanilla bridge with IP literal and 40-hex fingerprint is accepted; hostname, malformed fingerprint, obfs4 parameters and scoped IPv6 are rejected. Bridges remain optional; Proxy → Tor can bootstrap via selected proxy chain without a bridge.
- [ ] Tor egress succeeds against a controlled HTTPS test endpoint and observed exit is a Tor exit, not the selected Xray proxy exit.
- [ ] Stopping VPN terminates Arti and releases the SOCKS listener.
- [ ] Arti restart after network change works; if not, error state remains visible and the app does not silently fall back to direct egress.
- [ ] In Tor Direct and Proxy → Tor, advanced routes to direct/node tags fail; in Tor → Proxy, only configured chain-node tags, Tor and block are allowed.
- [ ] Tor Direct: Arti bootstrap uses physical underlay and user egress exits Tor.
- [ ] Proxy → Tor: Arti uses local Xray SOCKS underlay and its bootstrap connections traverse the selected proxy chain before Tor.
- [ ] Tor → Proxy: first proxy outbound connects through Arti SOCKS; egress is the selected proxy server.
- [ ] In Proxy → Tor and Tor → Proxy modes, multi-hop proxy chain ordering is verified with packet capture and controlled endpoints.
- [ ] All three modes fail closed if any required component/hop stops; no direct fallback occurs.

## 3. Subscription groups and imports
- [ ] Importing different HTTPS URLs creates independent groups; re-importing the same URL updates its group.
- [ ] Each group refreshes independently; failed refresh preserves its last working nodes and URL.
- [ ] URL edit validates and updates only the selected group.
- [ ] Copy URL, Share link, QR display/save/share and per-group delete work.
- [ ] Deleting a node affects only its owning group and remains hidden after refresh; restore-hidden-nodes reimports it.
- [ ] Deleting a group does not affect other groups.
- [ ] Universal importer parses available nodes and HTTP metadata (usage, total quota, expiry, update interval, support URL) without provider selection.

## 4. App routing matrix

Test `ALL`, `ONLY_SELECTED`, and `EXCLUDE_SELECTED` independently:

- [ ] `ALL`: a browser not selected in any list sees the configured proxy/Tor exit; DROP//OFF own package uses underlay for engine/Arti sockets.
- [ ] `ONLY_SELECTED`: only allow-listed apps enter the VPN; the DROP//OFF package and unselected apps use system networking.
- [ ] `EXCLUDE_SELECTED`: selected apps bypass; other apps use the VPN.
- [ ] Changing the list requires reconnect and does not mix Android allowlist and denylist calls.
- [ ] Removing an app from the device does not crash the VPN; stale entries are skipped or the empty allowlist is rejected.

## 5. Guard and Panic Wipe

- [ ] PIN validation rejects fewer than 6 digits, more than 12 digits and low-entropy repeated PINs.
- [ ] Five wrong PIN attempts trigger a persisted 30-second delay; delay escalates after further failures and survives app process restart.
- [ ] Correct PIN clears the encrypted failure counter; disabling Guard clears verifier and lockout state.
- [ ] Correct PIN unlocks; incorrect PIN is rejected and lockout backoff is observed.
- [ ] Leaving the app locks the Guard screen; returning requires PIN.
- [ ] Panic Wipe stops Xray, Arti and TUN before deletion.
- [ ] On success, the encrypted SharedPreferences are empty/removed, Keystore alias is absent, Arti state is absent, app-private files/cache and databases are removed.
- [ ] On stop/delete failure, the UI reports incomplete wipe and does not claim success.
- [ ] After a successful wipe, the same running ViewModel does not recreate old diagnostics/keys. New HTTPS subscription or share-link import re-arms VPN state events and starts a fresh local session without force-stop.
- [ ] Confirm the UI language accurately says logical deletion, not forensic erase.

## 6. Connection Intelligence

- [ ] Metrics endpoint is reachable only over loopback while Xray runs.
- [ ] Upload/download totals count the TUN inbound only (not each proxy-chain hop).
- [ ] Counters are bounded and do not crash the app on invalid/oversized metrics JSON.
- [ ] Diagnostics export includes fixed metadata and event titles only; it excludes subscription URL, endpoint, node tag, package names, bridge lines and raw config.

## 7. Local Security & Anti-Exposure (P2.2)

- [ ] Every VPN connect attempt allocates new high loopback ports for Arti SOCKS and Xray metrics; Proxy → Tor also receives a unique authenticated underlay port.
- [ ] Proxy → Tor Xray SOCKS inbound binds only `127.0.0.1`, uses `auth=password` and one-time 144-bit/256-bit credentials.
- [ ] Proxy → Tor Arti `outbound_proxy` uses the same authenticated loopback credentials; missing, malformed, mismatched or non-loopback credentials abort startup.
- [ ] Verify credentials are not present in SecureStore, preferences, diagnostic event payloads, logs, exported reports or on-disk Xray/Arti config. Confirm they exist only transiently in app/service memory, Arti CLI `-o` argv and native core memory during the active session.
- [ ] Verify a request without credentials is rejected by the Xray underlay; a request with current credentials succeeds; the previous session credentials fail after reconnect.
- [ ] Verify metrics client follows the active randomized port and resets it on disconnect/error/Panic Wipe.
- [ ] Verify no proxy/metrics endpoint binds to `0.0.0.0` or a LAN address.
- [ ] Verify VPN service retains `BIND_VPN_SERVICE` permission; no unnecessary exported services/receivers/providers or `QUERY_ALL_PACKAGES` permission are added.
- [ ] Verify `allowBypass()` is not enabled and all per-app routing exceptions match the selected user policy.
- [x] User-confirmed runtime launches Arti from `nativeLibraryDir`; HOME/XDG directories are `0700`, config/log files are `0600`. No app-private executable copy is part of the current runtime path.
- [ ] Record as residual: Arti 2.9.0 SOCKS and Xray metrics listeners are loopback-only and randomized but unauthenticated. Confirm the UI/docs do not claim they are inaccessible to a same-device port scanner.
- [ ] Record as platform boundary: the VPN/TUN is system-visible on stock Android; arbitrary network namespaces and per-UID loopback firewalling require root/system privileges.

## 8. Production release gate

- [ ] Production keystore is stored outside the repository and backed up securely.
- [ ] `DROP_OFF_KEYSTORE`, `DROP_OFF_KEYSTORE_PASSWORD`, `DROP_OFF_KEY_ALIAS`, `DROP_OFF_KEY_PASSWORD` are supplied to `scripts/release.ps1` through the local shell/secret manager.
- [ ] Release script requires the Arti binary, runs all unit tests and inspects JUnit XML before `assembleRelease`.
- [ ] `apksigner verify --verbose --print-certs` passes.
- [ ] SHA-256 sidecar is generated and stored with the release artifact.
- [ ] Release artifact is installed on a clean device and VPN/device acceptance tests are completed.

P2.2 is marked **functionally accepted by the user** based on their device test. This is distinct from a formal production certification: the remaining checklist items document tests not independently observed in the authoring environment. The source ZIP itself is not a signed APK.
