# P0 network acceptance plan

Run on a physical Android device with a real test subscription. Record device model, Android version, operator/Wi-Fi, Xray version and timestamp. Never paste subscription bearer URLs or outbound JSON into the report.

## A. Install and VPN lifecycle

- [ ] Install debug APK on ARM64 Android 9+.
- [ ] First connect triggers Android's VPN consent dialog.
- [ ] Declining consent leaves the app disconnected and produces no false Connected state.
- [ ] Accepting consent establishes TUN and starts Xray.
- [ ] Notification shows foreground service and accurate connection state.
- [ ] Disconnect stops Xray, resets libXray DNS resolver and closes the TUN descriptor.
- [ ] Repeated connect/disconnect cycles do not leak file descriptors or create duplicate native instances.
- [ ] Revoke VPN from Android Settings; app transitions to disconnected/error and closes native state.

## B. Traffic and DNS

- [ ] IPv4 egress address is the selected proxy exit.
- [ ] IPv6 egress address is the selected proxy exit or IPv6 is demonstrably unavailable; never silently bypass.
- [ ] DNS leak test shows DNS queries use the configured tunnel path.
- [ ] Test UDP/QUIC, TCP/TLS, WebSocket and gRPC where supported by the test subscription.
- [ ] Xray server hostname resolution succeeds while the VPN is starting and after network handoff.
- [ ] Protected engine sockets do not loop back into the VPN TUN.
- [ ] Wi-Fi to mobile-data transition does not leave a stale connected state.

## C. Subscription providers

### Remnawave

- [ ] Import a user-scoped HTTPS subscription URL.
- [ ] Verify `x-hwid`, `x-device-os`, `x-ver-os`, `x-device-model` are sent.
- [ ] Valid Xray JSON and Base64/share-link bodies parse to at least one usable outbound.
- [ ] Device cap denial (`x-hwid-max-devices-reached`) is shown as a provider restriction, not a generic network failure.
- [ ] Missing/unsupported HWID response is surfaced distinctly.
- [ ] Base64-prefixed `announce` is decoded and displayed.

### 3x-ui

- [ ] Import a user-scoped subscription URL from the panel's subscription server.
- [ ] `Subscription-Userinfo` upload/download/total/expire fields display accurately.
- [ ] Test both Base64 share-link body and direct Xray JSON / raw URI output modes.
- [ ] Verify refresh updates node set and metadata only after successful parse.

## D. Failure and last-known-good state

- [ ] DNS failure, TLS failure and timeout do not delete stored nodes.
- [ ] HTTP 403, 404, 451 and 5xx are distinguished.
- [ ] HTTP 200 with empty body is not treated as an empty successful profile.
- [ ] Invalid subscription that parses to zero proxy nodes does not replace the previous profile.
- [ ] Redirect loops and HTTP downgrade redirects are rejected.
- [ ] Response above 16 MiB is rejected.

## E. Leak / privacy checks

- [ ] With tunnel active, test IPv4 and IPv6 outside-tunnel bypass paths.
- [ ] Inspect DNS requests during startup, reconnect and disconnect.
- [ ] Confirm app does not open direct `panel/api` administrative endpoints.
- [ ] Confirm subscription URL, HWID and outbound secrets are absent from logcat and crash reports.
- [ ] Confirm app data backup is disabled.
- [ ] Confirm cleartext URL import is rejected.

## Acceptance gate

P0 is not considered network-ready until all A, B and C checks pass on at least one Android 14+ physical device and the critical failure/leak tests in D/E pass. Add a second Android version and at least one OEM device before public distribution.
