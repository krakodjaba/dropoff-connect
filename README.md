# DROP//OFF Connect

**Private network infrastructure for Android.** DROP//OFF Connect is an Android VPN client built around Xray/libXray and Tor/Arti. It focuses on explicit routing topologies, independent connection profiles, local diagnostics and minimizing persistent exposure of connection secrets.

[![Android CI](https://github.com/krakodjaba/dropoff-connect/actions/workflows/android-ci.yml/badge.svg?branch=main)](https://github.com/krakodjaba/dropoff-connect/actions/workflows/android-ci.yml)

> **Project status:** active development. The current source baseline is the P4.3.0 Runtime Recovery candidate. Main-branch CI and PR release-tooling validation are green. A production-signed APK has not yet been published. Physical-device acceptance, end-to-end topology validation and gateway packet capture remain pending. A green build is not proof of leak-free networking.

## Capabilities

- Import VLESS and Hysteria2 nodes, HTTPS subscriptions and individual share links.
- Keep independent subscription groups and a separate local profile for manually imported links.
- Run Xray through the bundled libXray Android AAR.
- Run Tor through Arti, with managed Lyrebird transports for Vanilla Bridge, obfs4, Snowflake and WebTunnel.
- Compose Tor Direct, Proxy → Tor and Tor → Proxy topologies.
- Observatory preflight, node selection and connection parameter tuning.
- Per-node Fingerprint, Fragment and Mux settings.
- DNS controls, per-app routing, tracker-protection settings, diagnostics and log export.
- AES-GCM protected local secrets backed by Android Keystore; Android backup and cleartext traffic are disabled.

## Current source baseline

| Property | Current value |
|---|---|
| Android application ID | \`digital.dropoff.mobile\` |
| Candidate version | \`0.4.0-p4.3.0-runtime-recovery\` |
| versionCode | \`20\` |
| minSdk / targetSdk | API 28 / API 36 |
| compileSdk | Android API 37.1 |
| Supported ABI | \`arm64-v8a\` |
| Android Gradle Plugin | \`9.5.3\` |
| Kotlin Compose plugin | \`2.5.0\` |
| Gradle Wrapper | \`9.9.4\` |
| JDK for CI/release | JDK 21 |
| libXray / Xray-core | \`v26.11.9\` |
| Arti | \`2.9.0\` |
| Lyrebird | \`0.10.1\` |

This is a development candidate, not a stable public release. The release tag must match the Gradle version exactly: \`v\` + \`versionName\`.

## Build locally (Windows 10/11)

Requirements: Windows 10/11 x64, JDK 21, Android SDK Platform API 37.1 and Platform Tools, and network access for uncached Gradle/dependency downloads.

The checked-in ARM64 Arti and Lyrebird runtime binaries and libXray AAR are pinned and verified during the Gradle build. NDK, Rust and Go are not required for ordinary packaging when the pinned binaries are present; they are needed only when intentionally rebuilding native components.

Run the complete local Debug build and integrity checks:

    .\scripts\build-ui.ps1

Or run individual Gradle tasks:

    .\gradlew.bat :app:testDebugUnitTest --rerun-tasks --console=plain
    .\gradlew.bat :app:assembleDebug --console=plain
    .\gradlew.bat :app:verifyDebugApkNativeIntegrity --console=plain

The Debug APK is created at \`app\build\outputs\apk\debug\app-debug.apk\`. Debug APKs are for development/testing and are not production release artifacts.

## CI and release pipeline

| Event | Workflow | Runner | Result |
|---|---|---|---|
| PR targeting \`main\` | \`.github/workflows/release-pr-validation.yml\` | GitHub-hosted Ubuntu | PowerShell syntax checks and Debug APK build |
| Push to \`main\` | \`.github/workflows/android-ci.yml\` | Dedicated self-hosted Windows x64 runner | JDK/SDK checks, PowerShell syntax, unit tests, Debug APK, native integrity, build artifact |
| Push of protected \`v*\` tag | \`.github/workflows/android-release.yml\` | Dedicated self-hosted Windows x64 runner + \`production\` environment | Signed Release APK, signature/fingerprint verification and GitHub Release |

### Production release trigger

A release starts by pushing a version tag that exactly matches the app's Gradle \`versionName\`. The current candidate would use:

    v0.4.0-p4.3.0-runtime-recovery

Do not create this tag merely to test CI. Create a release tag only after device acceptance and the publication checklist are complete.

The release workflow rejects a tag unless: (1) it matches the supported version format and exact Gradle \`versionName\`; (2) it points to the exact current \`main\` commit; (3) GitHub reports the tag protected by the active \`v*\` ruleset; (4) production signing secrets are available in the \`production\` environment; and (5) Release build, native integrity, APK signature and pinned signer fingerprint checks pass.

The workflow publishes the production-signed APK, SHA-256 checksums, build manifest, source archive, notices and pinned Xray-core source archive. It does not publish the Debug APK.

See [release engineering](docs/RELEASE_ENGINEERING.md) for signing setup and the release procedure. Never commit a keystore, private key, signing password or local signing properties.

## Architecture and security

- [Architecture](ARCHITECTURE.md)
- [Security model and limitations](docs/SECURITY_MODEL.md)
- [Fail-closed and packet-capture test plan](docs/FAIL_CLOSED_TEST_PLAN.md)
- [Logging and diagnostics](docs/LOGGING.md)
- [Build and release engineering](docs/RELEASE_ENGINEERING.md)
- [Current build status](docs/BUILD_STATUS.md)
- [Publication checklist](docs/PUBLICATION_CHECKLIST.md)
- [Known third-party components and notices](docs/THIRD_PARTY_NOTICES.md)

DROP//OFF does not claim that a normal Android application can hide the system VPN interface from other apps, create arbitrary network namespaces, isolate processes under separate kernel UIDs or guarantee no traffic leaks without physical-device testing. Android VPN status, unit tests and a successful APK build are not substitutes for gateway packet capture.

## Contributing and vulnerability reports

1. Open an Issue before substantial architectural changes.
2. Create a focused branch from \`main\`.
3. Add or update tests.
4. Run the local build script or relevant Gradle checks.
5. Open a PR with scope, test evidence and known limitations.

See [CONTRIBUTING.md](CONTRIBUTING.md). Report vulnerabilities privately according to [SECURITY.md](SECURITY.md). Do not publish real subscription URLs, credentials, private keys or unredacted diagnostic bundles in public Issues.

## License

First-party DROP//OFF files whose rights belong to the project are licensed under Apache License 2.0; see [LICENSE](LICENSE). Third-party components retain their own licenses. In particular, Xray-core remains MPL-2.0; the MIT license of the libXray wrapper does not replace Xray-core's license.

Known component versions and notices are summarized in [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md). This is an informational, non-exhaustive list, not a complete SBOM, exhaustive transitive dependency license inventory or legal audit.

The project retains known LICENSE/NOTICE texts, dependency declarations, source pins and the pinned Xray-core source-delivery material. Automated SBOM generation and transitive license-inventory gates were deliberately removed from CI and release. No complete dependency license audit is claimed.
