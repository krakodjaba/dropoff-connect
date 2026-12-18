# P3.1 — Network State Engine

## Goal

Track Android's current default physical network while the VPN is active, bind the VPN's underlying-network metadata to that exact Android `Network`, and surface transitions without storing identifying network metadata.

## State model

`NetworkSnapshot` contains:

- transport class: Wi-Fi, cellular, Ethernet, other, or none;
- `NET_CAPABILITY_INTERNET`;
- `NET_CAPABILITY_VALIDATED`.

The snapshot deliberately excludes SSID, BSSID, IP addresses, DNS server addresses, cellular identifiers and `Network.toString()` values.

## Runtime behavior

1. Establish the full-tunnel TUN with IPv4 `0.0.0.0/0` and IPv6 `::/0` routes.
2. Register a default-network callback.
3. On availability, set the exact callback `Network` as the VPN underlay and mark validation pending.
4. On capability changes, update transport/Internet/validation state and keep the exact network selected as underlay.
5. On loss, clear the underlay list only if the lost network is still selected. This avoids a delayed loss callback for the previous network clearing a replacement.
6. Publish the summary in VPN state and the foreground notification.
7. Unregister the callback and restore default-underlay behavior during teardown.

## Fail-closed properties and limitations

- User traffic remains routed into the TUN by both IPv4 and IPv6 default routes while the VPN is alive.
- The app does not enable `allowBypass()`.
- When the selected physical network is lost, the service does not choose an unrelated stale network; it clears the explicit underlying-network list.
- This is not a packet-level leak test and does not guarantee seamless migration of existing sockets, Xray sessions or Arti circuits.
- App process death is outside this service callback's control. For OS-enforced protection after service/process failure, the user must configure Android's Always-on VPN and Lockdown (Block connections without VPN) in system settings, if the device exposes those controls.
- The application cannot programmatically grant itself Android lockdown authority.

## P3 follow-up

- P3.2: Android Always-on / Lockdown setup guidance and explicit kill-switch state/diagnostics.
- P3.3: DNS, IPv4 and IPv6 leak validation with controlled endpoints and clear pass/fail results.
- P3.4: Wi-Fi/LTE/captive-portal transition handling, bounded reconnect and stale-session cleanup.
- P3.5: Tor-specific bootstrap/circuit recovery and strict fail-closed verification.
- P3.6: Network Exposure Audit report.

## Acceptance tests

- Unit tests cover the pure snapshot policy.
- Device tests must verify Wi-Fi → LTE, LTE → Wi-Fi, no-network interval, captive portal, VPN revoke, service stop, and process death with Android Lockdown enabled/disabled.
- Packet capture / controlled IPv4 and IPv6 endpoints are required before claiming leak resistance.
