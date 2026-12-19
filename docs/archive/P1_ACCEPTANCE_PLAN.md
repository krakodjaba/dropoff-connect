# P1 acceptance plan

Run on a physical Android device with a real test subscription. Record device model, Android version, operator/Wi-Fi, Xray version and timestamp. Never paste subscription bearer URLs, package lists or outbound JSON into the report.

## 0. Baseline

- [ ] Install the P1 debug APK over the previously accepted P0 build.
- [ ] Existing subscription and nodes remain readable after update.
- [ ] Connect in default `ALL` mode; verify baseline egress and user-reported no-leak checks still hold.
- [ ] Disconnect/reconnect 10 times; no stuck service or stale `CONNECTED` state.

## 1. Per-app routing

- [ ] `ALL`: two test apps and system browser route through the selected egress; DROP//OFF itself is excluded from TUN so engine/Arti underlay sockets do not loop.
- [ ] `ONLY_SELECTED`: select one app; verify it exits via proxy while an unselected browser exits via normal ISP/mobile connection.
- [ ] `ONLY_SELECTED`: empty selection is rejected before service start.
- [ ] `EXCLUDE_SELECTED`: selected app exits directly; unselected apps exit via proxy.
- [ ] Switch Wi-Fi/mobile network with each mode; selected routing policy remains correct after reconnect.
- [ ] Uninstall a selected package; next VPN start reports an error if no allow-listed app remains, and otherwise ignores stale entries safely.
- [ ] Verify package names are not present in shared diagnostics or subscription HTTP requests.

## 2. DNS Control

For each preset Cloudflare / Google / Quad9:
- [ ] Connect with DoH selected; check A and AAAA resolution from browser and common apps.
- [ ] DNS leak test identifies the intended DoH provider / path, not the ISP resolver.
- [ ] Capture traffic during normal browsing: app DNS must not leave as plaintext UDP/TCP 53 except the documented libXray process bootstrap resolver endpoint.
- [ ] Test custom IPv4 DoH with a trusted endpoint whose certificate includes that IP address.
- [ ] Test custom bracketed IPv6 DoH with a trusted endpoint whose certificate includes that IP address.
- [ ] Custom hostname-only URL and HTTP URL are rejected before VPN start.
- [ ] Test applications that use SRV/SVCB/HTTPS DNS records; note any incompatibility due to current Xray DNS outbound A/AAAA scope.

## 3. Chain Studio

- [ ] One-node mode remains unchanged.
- [ ] Two-hop chain: ENTRY → EXIT. Verify the observed external IP is EXIT and packet/server counters show both hops.
- [ ] Three-hop chain: ENTRY → RELAY → EXIT. Verify the external IP is EXIT and each upstream hop shows traffic.
- [ ] Reorder chain and reconnect; actual path changes accordingly.
- [ ] Duplicate node and missing node are rejected.
- [ ] Four-hop chain is rejected.
- [ ] Test VLESS/REALITY, WebSocket/gRPC and UDP-capable transports used by real subscriptions; record unsupported combinations.
- [ ] Disconnect/reset chain; normal single-node connection works again.

## 4. Tracker Protection

- [ ] Feature is disabled by default; enabling requires reconnect. Invalid tracker text must not block connection while the feature is disabled.
- [ ] Query a domain in the tracker list; DNS response is REFUSED or request is blackholed.
- [ ] Test domain suffix behavior (e.g. `doubleclick.net` and a subdomain).
- [ ] Test invalid wildcard/regex and more than 1500 entries are rejected.
- [ ] Remove a domain from the list; it resolves after reconnect.
- [ ] Ensure core destinations / subscription hosts are not accidentally included in the tracker list.
- [ ] Validate false positives with frequently used applications and websites.

## 5. QR import/export

- [ ] Export one selected VLESS/REALITY node to QR; scan it with another trusted Xray client.
- [ ] Import the generated QR image back into DROP//OFF; same endpoint/protocol is available.
- [ ] Import QR image from Android gallery / document provider.
- [ ] Invalid image, QR with no data and file larger than 24 MiB fail gracefully.
- [ ] Export payload over 2600 UTF-8 bytes is rejected with a clear message.
- [ ] Android 10+ stores PNG in `Pictures/DROP-OFF`; Android 9 shows a clear unsupported message.
- [ ] Share sheet text and QR contain credentials; confirm user-facing warning is visible.

## 6. Diagnostics

- [ ] Xray version and network state are populated.
- [ ] `pingBatch` runs only while managed VPN is stopped; it is disabled during STARTING/CONNECTED/STOPPING.
- [ ] Event list is capped at 100 after repeated connect/disconnect and import attempts.
- [ ] Exported report contains no subscription URL, `vless://` / `vmess://` URI, private key, UUID, package name, raw node tag, endpoint or outbound JSON. Event details are intentionally omitted from the export.
- [ ] Share report after failed subscription import and confirm the last good profile is retained.

## 7. Build/test checks

```powershell
.\gradlew.bat --stop
.\gradlew.bat :app:testDebugUnitTest --rerun-tasks --console=plain
.\gradlew.bat :app:assembleDebug
```

- [ ] All unit tests pass; zero failures/errors/skips.
- [ ] `adb install -r` installs the debug APK.
- [ ] No `AndroidRuntime` fatal exception on launch or while navigating all P1 screens.
- [ ] Logcat and exported diagnostics contain no subscription bearer URL or outbound secret.

## Acceptance gate

P1 is accepted only after build/unit checks and device checks 1–7 pass for the features intended to be enabled. A successful APK build alone does not demonstrate per-app routing, DoH, chaining, tracker filtering or no-leak behavior.
