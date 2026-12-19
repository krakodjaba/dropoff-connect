# P3.1 changelog — Network State Engine

- Added default-network monitoring to the active VPN service.
- Bound the VPN underlay to the exact Android `Network` reported by the default-network callback.
- Added transport and Internet-validation status to VPN diagnostics and foreground notification.
- Added stale-network callback protection and explicit underlay clearing on network loss.
- Added lifecycle cleanup for the callback on disconnect, startup failure, Panic Wipe and service destruction.
- Added pure policy tests for Wi-Fi, cellular, no-Internet and no-underlay states.
- Updated version to `0.4.0-p3.1` / versionCode `7`.
- Updated P2 acceptance documentation to reflect the user's functional acceptance while retaining explicit formal-test limitations.

## P3.1.1 — Subscription, connectivity and live UX

- Added `subscription-refill-date` and `profile-web-page-url` response header support and persisted metadata.
- Corrected Xray expvar parsing to consume the actual `stats.inbound.<tag>.uplink/downlink` schema. The old parser incorrectly required an extra `traffic` path segment, which could leave traffic counters and speed at zero.
- Added live byte/s rates sampled from Xray TUN inbound counters every two seconds.
- Added independent one-minute underlay and effective VPN-route HTTPS probes; UI and foreground notification now reflect egress health rather than treating service startup as connectivity proof.
- Updated home subscription and traffic panels, node-group quota summaries, and compact expandable error details.
- Android build/device validation remains pending; see `P3_1_1_CONNECTIVITY_SUBSCRIPTION_UX.md`.


## P3.2 UI — minimal navigation and visual system

- Reorganized primary navigation into Home, Observatory, Connections, and More.
- Refined graphite/cyan/acid-green design tokens, card hierarchy, spacing, and typography.
- Separated subscription profiles from node configurations in Connections; secondary profile actions are disclosed on demand.
- Surfaced the existing manual selected-node probe in Observatory.
- Smart Select is presented as inactive; no automatic probing or selection logic is claimed.
- Added settings hub for existing routing, chain, diagnostics, and security screens.
- No VPN, Xray, Arti, storage, subscription, or service logic changed.


## P3.3 — Observatory and ping controls

- Added selectable HTTP GET, HTTP HEAD, TCP CONNECT and ICMP/system-reachability probe methods.
- Added per-node, per-profile, all-node and all-profile scans.
- Added a temporary, authenticated loopback SOCKS probe engine that binds each tested request to its intended Xray outbound; ports and credentials are generated for each scan.
- Added Manual, Auto, Less Ping and Stability connection modes below the Home Connect button. Smart selection probes before VPN startup and applies the selected node before starting the tunnel.
- Added packet-loss, median latency and jitter aggregation plus Stability ranking policy and JVM policy tests.
- Node probe actions are disabled while VPN is active or another scan is running. Active-tunnel health checks remain unchanged.
- Increased versionCode to 10 and versionName to `0.4.0-p3.3-observatory`.
- Limitations: no active-route failover, no continuous alternative-node scans, no persistent long-term probe history; ICMP/system reachability bypasses the proxy; complex chain/Tor → Proxy auto-selection is not supported.
