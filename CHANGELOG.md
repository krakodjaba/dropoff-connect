# Changelog

## 0.4.0-p4.3.3-multi-abi — pre-release

This pre-release adds production multi-ABI APK packaging for `arm64-v8a`, `armeabi-v7a`, `x86`, and `x86_64`, plus a Universal APK. CI validates native ELF architecture, Android interpreter, PIE and 16 KiB PT_LOAD alignment, package contents, checksums, and production signing identity. **Physical runtime testing has been completed only on `arm64-v8a`.** The other ABI variants and Universal APK have CI build/package verification only and have not been independently runtime-tested on representative devices or emulators. Gateway packet capture remains pending. This is not a stable release.

- Added five production APK outputs: four ABI-specific APKs and one Universal APK.
- Added per-APK SHA-256 manifests and verification of packaged Arti/Lyrebird native libraries.
- Added production signature and certificate fingerprint verification for every APK.
- Kept Debug multi-ABI APKs as development artifacts; they are not published as production Releases.
- Clarified runtime test coverage: only `arm64-v8a` has physical-device runtime validation.

## 0.4.0-p4.3.2-runtime-recovery — pre-release

This pre-release includes runtime recovery and profile/subscription handling fixes, plus hardened production packaging and version-specific release notes. Automated build and packaging checks passed for all four ABIs. **Physical runtime testing has been completed only on `arm64-v8a`.** The `armeabi-v7a`, `x86`, and `x86_64` variants, as well as the Universal APK, have not been independently runtime-tested on representative devices or emulators. Gateway packet capture remains pending. This is not a stable release.

- Fixed share-link import model: standalone local profile instead of clearing the subscription list.
- Added node merging, duplicate outbound deduplication and tag-conflict resolution.
- New HTTPS subscriptions should no longer switch the active profile unnecessarily.
- Legacy standalone nodes migrate to a local group when a subscription is added.
- Successful rollback after startup failure publishes DISCONNECTED to permit retry.
- Added emergency runtime reset by holding the main button for five seconds.
- Removed hard-coded ADB IP/port from CI diagnostics; target is discovered dynamically or via DROP_OFF_ADB_DEVICE.
- Debug APKs remain development artifacts and are not published as production Releases.
- Production Release publication requires the configured signing identity and signature verification.
- Fixed Hysteria2/Hysteria outbound endpoint extraction from settings.servers arrays; added unit tests for both forms.

## 0.4.0-p4.2.0-ui-polish

- Typography, action and popup-control polish.
- Light/Dark themes and accent presets.
- Per-node Fingerprint / Fragment / Mux and improved Observatory recovery visibility.
- Clearer settings and routing editor.

## 0.4.0-p4.1.0-smart-friendly

- Contextual connection parameters on node cards.
- Node search and progressive disclosure of settings.
- Clearer Observatory and Smart Select states.

## 0.4.0-p4.0.0-connection-recovery

- Adaptive TLS/REALITY parameter recovery.
- Improved connection cards and per-node diagnostics.
- Expanded Xray routing matchers and visual rule builder.

- Hardened production release packaging: generate SHA-256 manifest without attempting to hash the manifest itself.
- GitHub Release description is populated from this version's changelog section and includes build provenance and verification scope.
