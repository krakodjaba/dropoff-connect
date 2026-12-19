# DROP//OFF Mobile P1 — change log

## Version

- Android `versionCode`: 2
- Android `versionName`: `0.2.0-p1`
- Xray engine wrapper: upstream `libXray v26.11.9` (archive SHA-256 pinned in `app/build.gradle.kts`)

## Added

1. **Per-app routing** — `ALL`, `ONLY_SELECTED` and `EXCLUDE_SELECTED`; local package inventory; encrypted local rule persistence; allow-list/deny-list applied when Android establishes the TUN.
2. **DNS Control** — Cloudflare, Google and Quad9 DoH presets plus custom HTTPS DoH restricted to IP-literal URLs; Android TUN DNS is redirected to Xray's DNS outbound; A/AAAA are hijacked into the built-in resolver and its outbound traffic is explicitly routed through the selected EXIT / proxy chain.
3. **Proxy Chain Studio** — ENTRY → RELAY → EXIT, up to three unique nodes, generated using `streamSettings.sockopt.dialerProxy`.
4. **Tracker Protection** — opt-in domain list with FQDN validation, Xray DNS `REFUSED` mapping and sniffed HTTP/TLS/QUIC blackhole rules.
5. **QR import/export** — import from a selected image using ZXing; export a single selected node as a QR image or share-link text; input and payload limits.
6. **Diagnostics** — network/VPN/Xray state, node `pingBatch` when the managed core is stopped, last 100 local events, and a redacted share report.

## Security and compatibility decisions

- No administrative 3x-ui or Remnawave credentials are embedded in the Android app; subscriptions remain user-scoped HTTPS URLs.
- `ONLY_SELECTED` and `EXCLUDE_SELECTED` intentionally send non-selected/selected apps respectively outside this VPN. The UI and security documentation describe this bypass behavior.
- Tracker filtering is opt-in and may cause false positives.
- Current DNS outbound hijack path handles A/AAAA; non-A/AAAA requests are returned as empty `NOERROR`. Validate apps requiring SRV/SVCB/HTTPS records.
- Custom DoH requires an HTTPS URL whose host is an IP literal, without credentials, scoped IPv6 or fragment. Google/Quad9 hostnames are locally pinned to provider IPs in Xray `dns.hosts` to preserve TLS SNI while avoiding a hostname bootstrap lookup.
- Multi-hop chain compatibility depends on the selected protocols and transports; physical-device tests are mandatory.
- `QUERY_ALL_PACKAGES` is used for the installed-app picker. Review distribution-policy requirements before Google Play publication.

## Verification status at handoff

- Static source checks: 75/75 passed.
- Policy-only local harness: 17/17 passed (pure Kotlin policies compiled separately; minimal JSON stubs used only for settings serialization boundary).
- Kotlin parser-level check: no syntax/parser diagnostics; unresolved Android/Compose symbols are expected because this handoff environment has no Android SDK classpath.
- 21 JUnit test methods are included in source; Android Gradle/JUnit execution was not performed in the handoff environment.
- P1 Android Gradle build, APK assembly, JNI runtime, packet routing, DoH, chaining, tracker filtering and QR round-trip have not been independently verified here. See `P1_ACCEPTANCE_PLAN.md`.


## Build fix 2026-12-13 — Compose ColumnScope slot

- Fixed `FeatureCard` content slot to use `@Composable ColumnScope.() -> Unit`, matching the receiver-lambda type expected by `Column`'s `content` parameter.
- Added the explicit `ColumnScope` import and a static regression check.
- This resolves the compile error reported at `DropOffApp.kt:644` during P1 Kotlin compilation.
- Android Gradle compilation still needs to be rerun in the user's Windows Android SDK environment; no device-level P1 verification is claimed by this patch.

- Bumped Android `versionCode` to 3 and `versionName` to `0.2.1-p1-fix1` so the repaired build supersedes the earlier P1 debug package.


## P2 superseding note

P2 narrows package visibility to the launcher `<queries>` intent and removes the historical `QUERY_ALL_PACKAGES` declaration described in the original P1 section. See `docs/P2_CHANGELOG.md` and `docs/ARCHITECTURE.md`.
