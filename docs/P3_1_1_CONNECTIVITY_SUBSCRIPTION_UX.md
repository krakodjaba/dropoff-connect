# P3.1.1 — Subscription, Connectivity and Live UX

## Scope

This mandatory increment is inserted after P3.1 Network State Engine and before P3.2 Always-on / Lockdown diagnostics. It closes the gap between a running Android VPN service and a usable proxy connection.

## Subscription response data

The HTTP client reads the public subscription response headers only; it does not call a panel admin API. In addition to `subscription-userinfo`, `profile-title`, `profile-update-interval`, `support-url`, `announce` and HWID flags, it now preserves:

- `subscription-refill-date` — Unix timestamp for the next traffic reset;
- `profile-web-page-url` — HTTPS profile page URL.

The home subscription card distinguishes three quota states: finite quota, `total=0` (unlimited), and missing quota header. It displays upload/download counters, expiry, refill date, update interval, support/announcement information, and the optional web profile link. `upload=0` is displayed as returned; the used total remains upload + download.

## Xray live traffic

The prior metrics parser expected an expanded `traffic.uplink/downlink` path. Current Xray `/debug/vars` expvars expose `stats.inbound.<tag>.uplink` and `stats.inbound.<tag>.downlink` directly. The parser now accepts the actual `stats.inbound.dropoff-tun.{uplink,downlink}` shape and the legacy expanded shape, while excluding outbound counters so proxy chains are not double-counted.

The UI samples counters every 2 seconds and derives byte/s rates from monotonic elapsed time. First samples and counter resets show zero rate; total counters remain cumulative for the current Xray session.

## Connectivity verification

A successful `VpnService` start is no longer treated as proof of working egress. Immediately after the core becomes active and then once per minute, the client runs two independent HTTPS probes to `https://www.gstatic.com/generate_204`:

1. Underlay probe bound to the exact physical `Network` selected by the VPN service's default-network callback.
2. Proxy egress probe through a dedicated Xray SOCKS5 inbound bound only to `127.0.0.1`. The listener requires per-session random username/password credentials and is routed explicitly to the configured exit outbound. It is not a public proxy and does not depend on the app's own process traffic entering the TUN (the app is excluded from TUN routing to prevent recursion).

The underlay probe uses HTTPS `HEAD`. The egress probe performs a SOCKS5 username/password handshake, sends a TLS-verified HTTPS `HEAD`, and falls back to `GET` if needed. The endpoint must return HTTP 204; redirects and captive-portal pages are rejected. The UI distinguishes a healthy proxy, unavailable Internet, and a non-responsive proxy despite a reachable underlay. Probe latency is shown only when the effective proxy route responds. The foreground VPN service performs the first probe immediately and repeats every 60 seconds, even while the UI is backgrounded; it updates the notification and shared VPN state.

The service's internal lifecycle remains `CONNECTED` while its TUN and core are alive; the user-facing connection indicator is based on the separate egress health result. This avoids tearing down a potentially recoverable tunnel just because one probe failed.

## UI changes

- Home shows `PROXY ONLINE`, `VERIFYING`, `NO EGRESS` or `OFFLINE` based on both core and active-route health.
- Home shows upload/download rates and session counters.
- Subscription quota treats `total=0` as unlimited rather than “not provided”.
- Node-group cards expose quota and expiry at a glance.
- Long operation errors are shortened in the main view; full details open in a dedicated dialog.

## Validation and limits

- Added JUnit regression cases for subscription refill/profile URLs, the actual Xray expvar shape, traffic-rate calculation, and counter resets. Static source checks passed; a separate pure Kotlin smoke harness executed the traffic-rate policy. The JUnit suite itself has not been run in this environment.
- Android Gradle/JUnit and APK assembly are not run in this environment because the Android SDK/build host is unavailable. Device validation is still required for physical Wi-Fi/LTE transitions, captive portals, DNS/IPv6 behavior, SOCKS5 probe integration across every Tor topology, and networks that block the `gstatic` endpoint.
- The health probe is an availability signal, not a packet-capture leak test and not proof of the final public exit IP. A successful response proves that the authenticated Xray health inbound reached the probe endpoint through the configured exit outbound.
- Subscription usage and expiry remain server-authoritative and update when the subscription is refreshed; they are not polled every minute.
