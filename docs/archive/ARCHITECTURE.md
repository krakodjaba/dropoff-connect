# DROP//OFF Mobile — architecture P2

```text
Compose UI
  └── MainViewModel
       ├── SecureStore (AES-GCM / Android Keystore)
       ├── SubscriptionHttpClient / SubscriptionParser
       ├── RoutingSettings / VpnPackagePolicyFactory
       ├── DnsSettings / TrackerDomainPolicy
       ├── ProxyChainPolicy / AdvancedRoutingPolicy
       ├── TorSettings / TorBridgePolicy
       │    └── ArtiRuntime (optional child process / local SOCKS5)
       ├── GuardPinPolicy / GuardLockoutPolicy
       ├── PanicWipeCoordinator
       ├── XrayMetricsClient / DiagnosticEvent
       ├── QrCodeTools (ZXing)
       └── DropOffVpnService
            ├── Android VpnService.Builder / TUN FD
            ├── VpnService.protect(fd)
            ├── optional Arti process startup/stop
            └── libXray.setDNS + invoke(runXray/stopXray)
```

## VPN lifecycle

1. User imports subscription; panel admin APIs are not called.
2. Response headers and body are validated; libXray normalizes supported share links into Xray outbounds.
3. Configuration and profile secrets are encrypted through Android Keystore-backed SecureStore.
4. ViewModel builds Xray JSON with selected node/chain, DNS/tracker policy, advanced route rules and optional Tor SOCKS egress.
5. VpnService establishes the TUN and applies one Android package allowlist or denylist.
6. VpnService starts Xray first so the loopback Arti-underlay SOCKS inbound is ready in Proxy → Tor mode; user traffic remains fail-closed while Arti is not yet available.
7. If Tor is enabled, VpnService starts the APK-extracted Arti executable from `nativeLibraryDir`, with app-private HOME/XDG directories, then waits for a loopback SOCKS handshake and a Tor TCP CONNECT before publishing VPN connected.
8. `VpnService.protect(fd)` excludes Xray/engine sockets from TUN. DROP//OFF package is excluded from package routing so Arti bootstrap does not loop into its own Tor egress. The TUN FD is passed to libXray using Xray config root `env.xray.tun.fd`.
9. On stop/failure, Xray, Arti and TUN are stopped in order. Panic Wipe checks each stop before deleting local state.

## Per-app routing

Android VpnService allows either `addAllowedApplication()` or `addDisallowedApplication()`, not both.

- `ALL`: deny only the app owner package so engine/Arti underlay sockets are not recaptured; all other apps are routed through TUN.
- `ONLY_SELECTED`: allow selected installed packages; the DROP//OFF owner is not in this allowlist; other apps use system networking.
- `EXCLUDE_SELECTED`: deny selected packages plus DROP//OFF; all other apps route through TUN.

Inventory is limited to launcher-visible applications through `<queries>` intent `MAIN` + `LAUNCHER`. No `QUERY_ALL_PACKAGES` permission is requested. Changes require reconnect.

## Arti / Tor

Arti runs as a child CLI process because the upstream CLI/API is not a stable Android FFI. The source archive includes an Android ARM64 PIE executable at `jniLibs/arm64-v8a/libarti.so`. Runtime validates ELF64/AArch64 and executes the APK-extracted `nativeLibraryDir/libarti.so` directly (no copy into app data), applies private `HOME`/`XDG_*` directories with `0700`, applies `0600` to config/log files, executes `--version`, then starts a session-randomized loopback SOCKS5 listener and verifies method negotiation plus TCP CONNECT.

Only vanilla bridges are accepted; bridge hostnames are blocked to avoid DNS bootstrap. Three explicit topologies are available: (1) Tor Direct — Arti bootstrap uses device underlay and application egress uses Tor; (2) Proxy → Tor — Arti `[channel].outbound_proxy` uses a local Xray SOCKS inbound routed through the selected proxy chain; (3) Tor → Proxy — first proxy outbound uses `streamSettings.sockopt.dialerProxy = dropoff-tor`. Proxy Chain Studio therefore remains available in both proxy-related modes. Direct/node advanced-routing bypass is rejected in Tor Direct and Proxy → Tor; Tor → Proxy permits only configured chain nodes, Tor and block targets; direct and unchained-node bypass is rejected.

## Guard / Panic

PIN verifier uses PBKDF2-HMAC-SHA256 with 210,000 iterations and a random 16-byte salt. Failed attempt count and next-allowed timestamp are encrypted in SecureStore and survive app process restarts. Guard is an app UI lock only.

Panic Wipe stops network components, deletes the encryption alias and encrypted preferences, databases and app-owned files/cache, then verifies removal. The APK executable is immutable installed package content; mutable sandbox deletion is not forensic flash overwrite.

## Subscriptions, events, advanced routing and metrics

Subscription URLs, metadata and nodes are stored in encrypted per-subscription groups. Each group can be refreshed, have its URL changed, copied/shared as a link or QR, or deleted independently; individual nodes can be removed without deleting their group. HTTP metadata is parsed from standard subscription headers. Recent Events is presented in an explicit journal dialog rather than a permanent endless feed. Advanced rules are parsed and validated before JSON emission, with bounds on rule count and source size; the editor shows live syntax validation and examples. Xray metrics are read from loopback only with `Proxy.NO_PROXY`, 1 MiB body cap and counters restricted to `dropoff-tun` inbound to avoid counting the Arti-underlay inbound or each proxy-chain hop.

## Release engineering

Gradle/AGP and upstream libXray are pinned. The Arti build helper pins 2.9.0 and verifies Android ELF architecture/interpreter/page alignment. Production release script requires signing variables, Arti binary, successful non-empty JUnit XML and apksigner verification. No OTA updater exists in P2.


## Local endpoint security (P2.2)

- Every VPN connect attempt receives newly allocated high loopback ports for Arti SOCKS, Xray metrics and, when applicable, the Proxy → Tor underlay. Runtime ports are not persisted.
- The Proxy → Tor Xray SOCKS inbound is `127.0.0.1`-only and uses one-time `SecureRandom` credentials. Arti sends its bootstrap connections through that authenticated underlay.
- The Arti SOCKS listener and metrics endpoint are loopback-only but unauthenticated in this Arti/Xray integration. Random ports reduce static discoverability; they are not a substitute for OS-level per-UID access controls.
- The VPN service is protected by `BIND_VPN_SERVICE`; Android backup and cleartext are disabled. No public SOCKS/HTTP inbound is provided for general LAN use.
- Stock Android does not allow this ordinary APK to hide its system VPN/TUN state from all apps or create arbitrary network namespaces. See `LOCAL_SECURITY_HARDENING.md` for residual exposure and verification gates.
