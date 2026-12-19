# DROP//OFF Connect

**An Android network-routing client built around Xray and Tor.** DROP//OFF Connect combines Xray/libXray, Tor/Arti and managed pluggable transports in a configurable Android VPN client. The project focuses on explicit routing topologies, local diagnostics and minimizing persistent storage of sensitive data.

[![Android CI](https://github.com/krakodjaba/dropoff-connect/actions/workflows/android-ci.yml/badge.svg?branch=main)](https://github.com/krakodjaba/dropoff-connect/actions/workflows/android-ci.yml) [![License: Apache-2.0](https://img.shields.io/badge/first--party%20code-Apache--2.0-blue.svg)](LICENSE)

> **Development status:** active development. Version **0.4.0-p4.3.2-runtime-recovery** is available as a published pre-release. Automated build and production-signing checks passed. Physical-device acceptance, complete routing-topology testing and gateway packet capture remain outstanding. A successful build or VPN-connected state does not prove leak resistance. This is not a stable release or an independently security-audited product.

## What it does

- Imports VLESS and Hysteria2 nodes, HTTPS subscriptions and individual share links.
- Keeps subscription groups and manually imported local profiles separate.
- Runs Xray through the bundled Android libXray AAR.
- Runs Tor through Arti, with Lyrebird-managed transports: Vanilla Bridge, obfs4, Snowflake and WebTunnel.
- Supports three routing topologies: **Tor Direct**, **Proxy → Tor** and **Tor → Proxy**.
- Provides Observatory for node checks and selection.
- Exposes per-node Fingerprint, Fragment and Mux settings.
- Includes DNS, per-app routing, tracker-protection settings, diagnostics and log export.
- Stores local secrets using AES-GCM with Android Keystore; Android backup and cleartext traffic are disabled.

## Routing model

| Topology | Traffic path |
|---|---|
| Tor Direct | Android app → Tor / Arti → destination |
| Proxy → Tor | Android app → proxy node → Tor / Arti → destination |
| Tor → Proxy | Android app → Tor / Arti → proxy node → destination |

These are configured routing modes, not a claim that every mode or transport has passed device-level leak testing. See [Security model and limitations](docs/SECURITY_MODEL.md) and [fail-closed test plan](docs/FAIL_CLOSED_TEST_PLAN.md).

## Current version

| Parameter | Value |
|---|---|
| Android application ID | `digital.dropoff.mobile` |
| Version | `0.4.0-p4.3.2-runtime-recovery` |
| versionCode | `22` |
| Release channel | Published pre-release |
| minSdk / targetSdk | API 28 / API 36 |
| compileSdk | Android API 37.1 |
| Native ABI | `arm64-v8a` |
| Android Gradle Plugin | `9.5.3` |
| Kotlin Compose plugin | `2.5.0` |
| Gradle Wrapper | `9.9.4` |
| CI/release JDK | `21` |
| libXray / Xray-core | `v26.11.9` |
| Arti | `2.9.0` |
| Lyrebird | `0.10.1` |

[Open the P4.3.2 pre-release and verified APK](https://github.com/krakodjaba/dropoff-connect/releases/tag/v0.4.0-p4.3.2-runtime-recovery).

## Build locally (Windows 10/11)

Requirements:

- Windows 10/11 x64;
- JDK 21;
- Android SDK Platform API 37.1 and Platform Tools;
- Internet access for Gradle/dependency downloads on a cold cache.

The bundled Arti and Lyrebird ARM64 binaries and libXray AAR are integrity-pinned and checked during the build. NDK, Rust and Go are not required for normal packaging with the checked-in native payloads; they are needed when intentionally rebuilding native components.

Run the full local Debug build and checks:

```powershell
.\scripts\build-ui.ps1
```

Individual Gradle tasks:

```powershell
.\gradlew.bat :app:testDebugUnitTest --rerun-tasks --console=plain
.\gradlew.bat :app:assembleDebug --console=plain
.\gradlew.bat :app:verifyDebugApkNativeIntegrity --console=plain
```

Output: `app\build\outputs\apk\debug\app-debug.apk`. Debug APK is for development/testing; it is not a production release and is not signed with the production signing identity.

## CI and release validation

The project uses automated checks for pull requests, main-branch changes and protected production version tags. The workflows validate PowerShell tooling, build the Android app, run unit tests, check native payload integrity and verify production APK signing before a release is published.

[Latest Android CI run #43 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50544885090).

CI validates the automated build pipeline. It does not replace physical-device acceptance, network fault injection or gateway packet capture.

## Production release

The current published pre-release is:

```text
v0.4.0-p4.3.2-runtime-recovery
```

The release includes the production-signed APK, SHA-256 checksums, build manifest and third-party license/notice materials. The pinned Xray-core source and corresponding license materials are provided separately.

The release workflow verifies that a protected version tag matches the exact current `main` commit and Gradle `versionName`, then builds and verifies the APK against the pinned production signing-certificate fingerprint.

## Documentation

- [Architecture](ARCHITECTURE.md)
- [Security model and known limitations](docs/SECURITY_MODEL.md)
- [Fail-closed and packet-capture test plan](docs/FAIL_CLOSED_TEST_PLAN.md)
- [Logging and diagnostics](docs/LOGGING.md)
- [Publication checklist](docs/PUBLICATION_CHECKLIST.md)
- [Known third-party components and notices](docs/THIRD_PARTY_NOTICES.md)
- [Contributing](CONTRIBUTING.md)
- [Security reporting](SECURITY.md)
- [Support the project](SUPPORT.md)

## Security boundaries

DROP//OFF does not claim that a regular Android app can hide the system VPN interface from other apps, create arbitrary network namespaces, isolate processes under separate kernel UIDs, or guarantee leak-free operation without physical-device testing. A VPN `CONNECTED` state, passing unit tests and a successful APK build are not substitutes for packet capture at an external gateway.

## Contributing and vulnerability reports

1. Check existing Issues and Pull Requests.
2. Open an Issue before substantial architectural changes.
3. Work on a dedicated branch from `main`.
4. Add/update tests and run relevant Gradle checks.
5. Open a PR describing the change, test evidence and known limitations.

Read [CONTRIBUTING.md](CONTRIBUTING.md). Report vulnerabilities according to [SECURITY.md](SECURITY.md). Do not post real subscription URLs, credentials, private keys or unredacted diagnostic archives in public Issues.

## License

First-party files in this repository, where project rights holders own the relevant rights, are licensed under Apache License 2.0; see [LICENSE](LICENSE). Third-party components retain their own licenses. In particular, Xray-core remains MPL-2.0; the MIT license of the libXray wrapper does not replace Xray-core's license.

Known versions and notices are listed in [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md). This is an explicitly incomplete informational inventory, not a complete SBOM, exhaustive transitive license inventory or legal audit.

Known LICENSE/NOTICE files, dependency declarations, source pins and Xray-core source-delivery materials are retained. Automated SBOM generation and transitive license-inventory gates are intentionally not part of CI/release. A complete license audit is not claimed.
