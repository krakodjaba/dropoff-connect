# P3.4 / P3.4.1 — Tor Pluggable Transports

## Scope

Add obfs4, Snowflake and WebTunnel to the existing local Arti Runtime while preserving Vanilla Bridge and both existing local chaining directions. No WARP, remote server dependencies, helper daemon on VLESS endpoints, or separate Android VPN service.

## Components

| Component | Role | Build artifact |
|---|---|---|
| Arti 2.9.0 + `pt-client` | Tor client, local SOCKS, managed PT supervisor | `libarti.so` |
| Lyrebird 0.10.1 | obfs4 / Snowflake / WebTunnel client transports | `liblyrebird.so` |
| libXray 26.11.9 | imported VLESS/config/subscription nodes and local chaining | existing AAR |
| Kotlin Chain Engine | config, selected route, session lifecycle and diagnostics | existing app |

## Client-side topologies

```text
obfs4 ─┐
Snowflake ─┼─> Arti/Tor SOCKS ─> selected VLESS chain ─> Internet
WebTunnel ─┤
Vanilla Bridge ┘

VLESS chain ─> Arti/Tor SOCKS ─> Internet
```

The first diagram is the existing Tor-before-proxy route (`Tor → Proxy`). The second uses the current `Proxy → Tor` topology: Xray's temporary authenticated loopback SOCKS is the Arti upstream; the user's traffic then exits through Tor.

## Configuration and fail-closed

- `TorTransportMode` is saved in encrypted Tor preferences. Old saved profiles with bridge text migrate to `BRIDGE`; old empty bridge profiles migrate to `DIRECT`.
- `TorBridgePolicy` validates transport-specific bridge lines and refuses transport mismatches.
- One Lyrebird executable registers all three supported protocols with Arti; Arti only invokes the protocol referenced by the selected bridge line.
- Arti `pt-client` feature is mandatory. The native build script enables it explicitly.
- In `Proxy → Tor`, `channel.outbound_proxy` is passed as a process-local Arti override. Arti 2.9's PT manager forwards it as PT `TOR_PT_PROXY`, preserving the selected Xray underlay for bridge connections.
- In `Tor → Proxy`, the Xray `dialerProxy` route points the first proxy outbound to `dropoff-tor`. No endpoint/server configuration is changed.
- If the helper is not packaged or its ELF header is not AArch64, the PT selection is blocked / runtime start fails. There is no silent direct fallback.

## Build

```powershell
$env:ANDROID_NDK_HOME = "$env:LOCALAPPDATA\Android\Sdk\ndk\<version>"
.\scripts\build-ui.ps1
```

This invokes `build-arti-android.ps1` if Arti's native build metadata does not confirm the `pt-client` feature, and `build-pt-android.ps1` if Lyrebird 0.10.1 is not present. `-RebuildNative` forces both. The PT build fetches Tor Project Lyrebird tag `0.10.1`: Git clone is attempted three times over HTTP/1.1; if GitLab smart-HTTP fails, the script downloads the official versioned GitLab tag archive and validates its project layout before building. An operator-supplied archive can be provided through `LYREBIRD_SOURCE_ARCHIVE` when the exact official tag was downloaded through another network path. The PT build downloads Go 1.27.3 (published SHA-256 verified), cross-compiles `android/arm64` with `CGO_ENABLED=1`, the NDK `clang.exe` driver with explicit `--target=aarch64-linux-android28` flags and `-checklinkname=0`, checks ELF64/AArch64, Android linker64 and 16 KiB+ LOAD alignment, and packages the helper.

## Acceptance checklist — Windows/device

- [ ] `build-ui.ps1` completes both native builds.
- [ ] `:app:testDebugUnitTest` passes; includes Tor bridge parser and Arti TOML tests.
- [ ] Debug APK contains both `libarti.so` and `liblyrebird.so` under `lib/arm64-v8a/`.
- [ ] Install on arm64 Android; verify app reports both binaries bundled.
- [ ] Vanilla Bridge still bootstraps and existing Tor → VLESS / VLESS → Tor flows continue.
- [ ] obfs4 line accepted; malformed/mismatched transport rejected; real bridge bootstraps.
- [ ] Snowflake starts with embedded defaults and bootstraps on the target network.
- [ ] WebTunnel bridge accepted and bootstraps.
- [ ] In Proxy → Tor + PT, packet capture confirms PT helper's bridge-side connections use the selected Xray underlay; no direct bootstrap bypass.
- [ ] In Tor → VLESS, packet capture confirms the first VLESS endpoint is reached through Arti SOCKS.
- [ ] Kill/restart VPN; verify Arti reaps helper process and ports are released.
- [ ] Wi-Fi/mobile switch and WAN loss: no silent direct fallback.
- [ ] Verify DNS, IPv4, IPv6, TCP and UDP behavior and confirm no direct leak outside the selected topology.

## Known remaining work

- Automatic BridgeDB/official source retrieval and refresh for obfs4/WebTunnel are not yet implemented. UI provides the official BridgeDB route and manual import.
- Snowflake defaults are pinned to Tor Project config update 2026-04-14 and must be refreshed when official defaults change.
- No Android Gradle build or real-network PT acceptance result is claimed by this source-preparation environment.


## P3.4.1 source-fetch resilience

The first Windows device attempt successfully built Arti 2.9.0 with `pt-client` but GitLab reset the Lyrebird smart-HTTP clone before the Go build began. P3.4.1 keeps the same upstream tag and build flags, retries Git clone three times using HTTP/1.1, and falls back to the official versioned GitLab archive. The extracted tree must contain both `go.mod` and `cmd/lyrebird`; otherwise the build stops. For restricted networks, `LYREBIRD_SOURCE_ARCHIVE` may point to a manually downloaded ZIP of the exact official tag. No third-party fork or prebuilt binary is used.


## P3.4.2 UI compile hotfix

The Windows P3.4.1 build successfully compiled and packaged the Lyrebird ARM64 helper, then failed at Kotlin compile because `RoutingScreen()` referenced `uriHandler` without declaring the Compose local in that function. P3.4.2 adds `LocalUriHandler.current` within `RoutingScreen()` only. No transport, routing, or VPN lifecycle logic changes.
