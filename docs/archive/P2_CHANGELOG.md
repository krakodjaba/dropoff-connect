# P2 changelog

## 0.4.0-p2 (versionCode 5)

### Added
- Arti 2.9.0 runtime copies the packaged ARM64 PIE into private app storage, validates ELF/linker execution and SOCKS5 readiness.
- Vanilla bridge validation, strict IP-literal rules and TOML config generation.
- Windows Android NDK cross-build script for `aarch64-linux-android` with 16 KiB ELF page-size verification.
- Guard PBKDF2 PIN verifier and encrypted persistent failed-attempt lockout state.
- Panic Wipe stop-before-delete lifecycle with deletion result checks.
- Advanced domain/IP/CIDR/port/network routing policy.
- Three Tor topologies: Tor Direct, Proxy → Tor (local Xray SOCKS underlay), and Tor → Proxy (Xray dialerProxy).
- Xray loopback metrics parser and traffic counters, TUN inbound only.
- Release signing gate, JUnit XML gate, apksigner verification and SHA-256 sidecar.
- Narrowed package visibility to launcher applications; removed broad package permission.

### Limitations
- Arti binary is included in the source ZIP; the build script also includes `static-sqlite` for reproducibility.
- Only vanilla bridges. No obfs4/Snowflake/WebTunnel, Tor ControlPort or identity rotation.
- No in-app OTA updater.
- Android/JUnit/Arti/device verification remains pending until run on a configured build host and physical Android device.

### P2.1.1 port-collision fix
- Moved the Proxy → Tor Xray SOCKS underlay from `127.0.0.1:10808` to `127.0.0.1:18080` because Android device diagnostics confirmed that 10808 is already held by a listener outside the app process (it remains LISTEN after `am force-stop`).
- Arti `[channel].outbound_proxy`, Xray inbound, service defaults and persisted-settings migration now use the same dedicated port. Existing saved value `10808` is migrated to `18080` at load time.
- Added a unit assertion for the dedicated port. Full Android build and device validation remain pending.

### P2.1 implementation pass
- Added encrypted subscription group model with migration from the former single-subscription storage, per-group refresh/edit/delete, persistent per-node exclusions with restore, URL copy/share and QR link/image export.
- Replaced provider selector with universal HTTPS subscription import; metadata is parsed from standard HTTP headers.
- Recent Events moved from a permanent list to an explicit journal dialog.
- Advanced Routing now shows live syntax validation and mode-specific outbound examples.
- Replaced the power glyph with a drawn connection-state icon and added a custom launcher/notification vector icon.
- Updated bridge serialization to include the `Bridge` directive expected by Arti configuration.


## 0.4.0-p2.2 — Local Security & Anti-Exposure

- Added `LocalProxySecurityPolicy`: SecureRandom-based ephemeral SOCKS credentials and OS-selected high loopback ports per VPN connect attempt.
- Proxy → Tor underlay now requires SOCKS5 password authentication; credentials rotate on every connect attempt and are passed to Arti via process-local `-o channel.outbound_proxy` (not written to persistent `arti.toml`).
- Arti SOCKS, Xray metrics and Proxy → Tor underlay endpoints use session-specific loopback ports; Arti and metrics remain unauthenticated where their current interfaces provide no supported auth control.
- Xray metrics client follows the active session port and clears it on disconnect/error/Panic Wipe.
- Arti launches directly from `nativeLibraryDir` with explicit HOME/XDG environment; no-exec app-data copying is removed.
- Added regression tests for credential generation/redaction, port exclusion, authenticated underlay configuration, missing-credential rejection and dynamic metrics port injection.
- Documented stock Android visibility of VPN/TUN and the absence of APK-level network namespace/per-UID firewall capabilities.
