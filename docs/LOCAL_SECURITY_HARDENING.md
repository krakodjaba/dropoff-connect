# Local Security & Anti-Exposure — DROP//OFF Mobile 0.4.0-p2.2

## Scope

This release adds practical local-endpoint hardening. It does **not** claim that an ordinary Android APK can make the system VPN/TUN invisible to other applications or create arbitrary Linux network namespaces.

## Implemented

### Per-session loopback endpoints

- When a VPN session is prepared, DROP//OFF allocates OS-selected high loopback ports for the Arti SOCKS listener and Xray metrics listener. In Tor-enabled sessions, a separate underlay port is also allocated. The selected ports are not persisted and are regenerated for each connect attempt.
- Arti's SOCKS listener is configured explicitly as `127.0.0.1:<session-port>`; DNS listener is disabled.
- Xray metrics binds to `127.0.0.1:<session-port>`. The in-app metrics client is updated with the active port and resets it to `0` on disconnect, startup error, or Panic Wipe.
- Port selection briefly binds a `ServerSocket` to port `0` and releases it for the engine. This contains an unavoidable bind race. Xray/Arti startup must fail closed if a competing process takes the selected port; there is no fallback to a fixed port or unauthenticated proxy.

### Authenticated Proxy → Tor underlay

- The Xray SOCKS inbound used only for Arti bootstrap in `Proxy → Tor` mode binds to `127.0.0.1` and requires SOCKS5 username/password authentication (`auth=password`).
- Every VPN start generates a 144-bit username and 256-bit password using `SecureRandom`; credentials are URL-safe, passed only to the explicit in-app VPN service intent and the Arti process-local `-o channel.outbound_proxy` override, and are not written to `SecureStore`, preferences, the persistent Arti TOML file, diagnostic events, or logs.
- The corresponding Arti receives `[channel].outbound_proxy` through a process-local CLI `-o` override with the same session credentials; the persistent TOML contains no credentials. The configuration validator rejects missing authentication, malformed credentials, non-loopback hosts and invalid ports.
- Credentials are replaced on the next connection attempt and become unusable when the Xray listener stops. No user-managed persistent password is created.

### Arti runtime hardening

- Arti is executed directly from the APK-extracted `nativeLibraryDir/libarti.so`; it is not copied into app data, which may be mounted `noexec` on Android devices.
- Per-app `HOME`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`, `XDG_CACHE_HOME`, `XDG_RUNTIME_DIR` and `TMPDIR` directories are created below `noBackupFilesDir/arti` and set to mode `0700`.
- Arti config and logs are set to mode `0600`; sensitive logging, debug permission and root execution are disabled.
- Legacy copied executable files from older builds are removed from the Arti private state directory. The packaged executable must exist, be executable and pass ELF64/AArch64 validation.

### Android exposure controls

- The VPN service remains explicitly protected by `android.permission.BIND_VPN_SERVICE`.
- App backup and cleartext traffic remain disabled. Package visibility stays limited to launcher activities; `QUERY_ALL_PACKAGES` is not requested.
- `VpnService.Builder.allowBypass()` is not enabled by this application. Per-app routing bypasses are explicit user policy (`ONLY_SELECTED` / `EXCLUDE_SELECTED`), not an implicit route fallback.

## Security boundaries and residual exposure

- Arti 2.9.0's documented CLI SOCKS listener supports loopback binding, but the configuration surface used here does not provide SOCKS username/password authentication. The Arti SOCKS port is therefore **randomized and loopback-only, not authenticated**. A sufficiently capable same-device application that scans local TCP ports may discover it. Do not describe random port rotation as an access-control boundary.
- The Xray metrics endpoint is also loopback-only and unauthenticated. Its port now rotates each VPN session; the endpoint returns bounded aggregate traffic counters. Dynamic ports reduce static discoverability, not determined local port scanning.
- Xray's authenticated underlay is protected against unauthenticated SOCKS use. Credentials exist briefly in the application process, service intent, Arti command-line argument vector (for the lifetime of the Arti child) and native configuration memory. They are not a defense against root, a compromised OS, privileged `/proc` inspection, debugging/instrumentation with same-UID privileges, or physical memory inspection. The command-line override avoids writing credentials to persistent TOML, but it is not an in-memory secret channel.
- Android `VpnService` creates a system VPN interface and system-managed VPN state/notification. Stock Android does not provide a supported API for an ordinary VPN app to hide that fact from every other app. DROP//OFF does not spoof interface names or falsify system network APIs.
- Ordinary applications cannot create arbitrary Linux network namespaces, attach Xray/Arti to separate namespaces, or install per-UID firewall rules without root/system privileges or device-owner/system integration. A separate process under the same app UID would not itself create a security boundary, so this release does not claim namespace isolation.
- The fixed TUN routing model and `ONLY_SELECTED` / `EXCLUDE_SELECTED` semantics are documented choices. An application intentionally excluded from VPN uses the normal system network and can observe its real network path.
- Port randomization is not a substitute for per-UID isolation. A future root/system edition could evaluate kernel firewalling, dedicated service UIDs, or a privileged network broker; these are not APK-only features.

## Verification status

- Unit tests are added for random session credentials, port exclusion, secret redaction, authenticated Proxy → Tor config generation, rejection of missing credentials, metrics-port collisions and Arti outbound proxy validation. They are not executed in this workspace because the pinned Gradle distribution could not be fetched.
- Static source/manifest audit: **192/192 checks passed**. A standalone Kotlin/JVM smoke harness compiled and ran the pure session-credential and Tor-settings policy classes successfully.
- An Android Gradle build, emulator/device test, port scan from a second package, packet capture, and full IPv4/IPv6/DNS leak suite must still be run on a developer workstation/device. Source-level checks are not proof of runtime isolation.
