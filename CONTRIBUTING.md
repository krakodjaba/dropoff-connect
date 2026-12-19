# Contributing to DROP//OFF Connect

Thanks for considering a contribution. Useful contributions include bug fixes, tests, documentation, security review and reproducible issue reports.

## Before you start

1. Check existing Issues and Pull Requests.
2. Open an Issue before proposing a new feature or architectural change.
3. Small, well-scoped fixes may be submitted directly as a PR; explain the problem and how you verified the change.

## Local build

Requirements: Windows 10/11 x64, JDK 21, Android SDK Platform API 37.1 and Platform Tools.

```powershell
.\scripts\build-ui.ps1
```

Minimum checks:

```powershell
.\gradlew.bat :app:testDebugUnitTest --rerun-tasks --console=plain
.\gradlew.bat :app:assembleDebug --console=plain
.\gradlew.bat :app:verifyDebugApkNativeIntegrity --console=plain
```

Avoid native rebuilds unless required. Changes to Arti or Lyrebird require upstream provenance checks, reproducible builds and updated integrity pins.

## Change guidelines

- One logical change per branch and PR.
- Do not commit directly to `main`.
- Add unit tests for new policies, parsers and state transitions.
- Do not change routing, Tor bootstrap or lifecycle behavior without fail-closed tests.
- Preserve local-data compatibility or provide a migration.
- A failed import parse/fetch must not mutate the existing profile.
- Do not add network requests, telemetry or analytics without documenting them in the README and privacy documentation.
- Never commit secrets, real subscription URLs, UUIDs, bridge lines, keystores, passwords or user logs.

## Pull requests

A PR should include:

- problem and solution summary;
- affected components;
- tests and results;
- compatibility and local-data impact;
- known limitations;
- screenshots for UI changes;
- confirmation that logs and examples are sanitized.

PRs may be returned for revision when behavior is not reproducible or verification is not documented.

## Code and documentation style

- Kotlin: small functions and explicit error/state handling.
- Do not suppress Xray/Arti/TUN shutdown errors.
- Do not report `DISCONNECTED` until cleanup is confirmed.
- Do not hard-code test-device IP addresses or ports.
- Do not log bearer URLs, credentials or full Xray configurations.
- User-facing documentation and messages should be in Russian; keep API and protocol names in their original form.

## Licensing

First-party source files in this repository, where project rights holders own the relevant rights, are licensed under Apache-2.0. Third-party libraries, native runtimes and bundled projects retain their own licenses; see [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md) and the root [LICENSE](LICENSE).

By submitting a contribution, you confirm that you have the right to submit it under the applicable project license. Do not contribute code, binaries, documentation or images with unclear provenance or incompatible terms.

## CI security

Pull requests from external forks do not execute arbitrary code on the persistent self-hosted TWS runner. This is intentional. After initial review, maintainers may move reviewed changes to a trusted internal branch or use an isolated runner. Do not bypass this control with `pull_request_target`.
