# Build and verification status

Last updated: 19 December 2026.

## Current source baseline

| Parameter | Value |
|---|---|
| Repository | krakodjaba/dropoff-connect |
| Default branch | main |
| Version candidate | 0.4.0-p4.3.0-runtime-recovery |
| versionCode | 20 |
| applicationId | digital.dropoff.mobile |
| minSdk / targetSdk | API 28 / API 36 |
| compileSdk | API 37.1 |
| ABI | arm64-v8a |
| Latest main CI | [Run #38 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50529354527) |
| Latest verified Debug artifact | dropoff-mobile-debug-38 |
| Artifact size | 41,765,812 bytes |
| Artifact SHA-256 | 74dc0b33514b5b12baa41e52b4534b545d90eb7d415037a41e565947968bbcaf |
| Production tag ruleset | Active for refs/tags/v* |
| Production-signed release | Not yet executed/published |
| Physical-device acceptance | Pending |
| Gateway packet capture | Not performed |

## Latest main CI

Workflow: `.github/workflows/android-ci.yml`.

[Run #38](https://github.com/krakodjaba/dropoff-connect/actions/runs/50529354527) was manually started against `main` and reported successful. Verified pipeline stages:

- [x] Windows self-hosted runner setup.
- [x] Checkout.
- [x] Android toolchain checks.
- [x] PowerShell syntax checks.
- [x] Unit tests.
- [x] Debug APK build.
- [x] Native payload integrity checks.
- [x] Local build output retention.
- [x] Actions artifact upload.

Artifact: `dropoff-mobile-debug-38`. Download it from the [run page](https://github.com/krakodjaba/dropoff-connect/actions/runs/50529354527). The artifact is temporary and follows the workflow's seven-day retention policy. Its SHA-256 is recorded above. This is a Debug artifact, not a production release.

## What CI does not verify

CI does not install the APK on a physical device, verify Tor bootstrap or every bridge/pluggable transport, test real Wi-Fi/cellular handover, capture packets at an external gateway, prove DNS/IPv4/IPv6 leak resistance, validate Guard/Panic Wipe against root/forensics, or perform a complete SBOM/transitive license audit.

A green CI run is evidence that the automated build pipeline passed. It is not device acceptance, a penetration test or a certification that network traffic cannot leak.

## Production release pipeline

Workflow: `.github/workflows/android-release.yml`.

The workflow is triggered by pushing a `v*` tag. It checks exact tag-to-Gradle-version matching, that the tag points to the current `main` HEAD, active tag protection, the `production` GitHub Actions environment and signing secrets, Release build, native integrity, APK signature and pinned signer certificate SHA-256.

The tag ruleset is configured for `refs/tags/v*` and protects release tags against deletion or update. GitHub API access used for this status review cannot read secret values or independently validate the actual keystore/password pair. The first signed release remains the operational proof that environment, runner and signing material work together.

Do not create the current candidate tag before physical-device acceptance and completion of [PUBLICATION_CHECKLIST.md](PUBLICATION_CHECKLIST.md).
