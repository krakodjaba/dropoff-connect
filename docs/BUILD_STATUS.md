# Build and verification status

Updated: 19 December 2026.

## Current baseline

| Property | Value |
|---|---|
| Repository | \`krakodjaba/dropoff-connect\` |
| Main branch | \`main\` |
| Current source candidate | \`0.4.0-p4.3.0-runtime-recovery\` |
| versionCode | \`20\` |
| applicationId | \`digital.dropoff.mobile\` |
| minSdk / targetSdk | API 28 / API 36 |
| compileSdk | API 37.1 |
| ABI | \`arm64-v8a\` |
| Main CI | [run #50527304454 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50527304454) |
| Main CI commit | \`e27c8abe32b3d3af756f85fbcaae92e1b1dd76b0\` |
| PR validation | [run #50526266367 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50526266367) |
| Production tag ruleset | Active for \`refs/tags/v*\` |
| Production-signed release | Not yet executed/published |
| Physical device acceptance | Pending |
| Gateway packet capture | Pending |

## Latest main CI

Workflow: \`.github/workflows/android-ci.yml\`.

Run [#50527304454](https://github.com/krakodjaba/dropoff-connect/actions/runs/50527304454) completed successfully on the self-hosted Windows x64 runner \`TWS-Connect\` for the main commit listed above.

Completed steps:

- [x] Checkout source.
- [x] Verify JDK 21 and Android SDK Platform API 37.1.
- [x] Parse-check selected PowerShell build/release scripts.
- [x] Run unit tests.
- [x] Assemble Debug APK.
- [x] Verify native runtime integrity in source and packaged APK.
- [x] Save local build outputs and metadata on the runner.
- [x] Upload Debug APK and build metadata as an Actions artifact.

The workflow retains its uploaded artifact for seven days and keeps the five most recent local runner builds. The artifact is a Debug build, not a production release.

## PR validation

Workflow: \`.github/workflows/release-pr-validation.yml\`.

Run [#50526266367](https://github.com/krakodjaba/dropoff-connect/actions/runs/50526266367) completed successfully on GitHub-hosted Ubuntu for PR #30. It validated release-related PowerShell script syntax and assembled a Debug APK. This keeps untrusted PR validation off the persistent self-hosted Windows runner and does not expose production signing secrets.

## Production release pipeline

Workflow: \`.github/workflows/android-release.yml\`.

The workflow is configured for pushes of \`v*\` tags. It requires active tag protection, exact tag-to-\`versionName\` match, tag commit equal to current \`main\` HEAD, the \`production\` GitHub Actions environment and its signing secrets, successful Release build, native integrity verification, APK signature verification and signer certificate SHA-256 pin match.

The tag ruleset is confirmed active and protects \`refs/tags/v*\` against deletion, update and non-fast-forward changes. The GitHub connector cannot read secret values or fully inspect environment-scoped configuration. Therefore the existence/usability of each signing secret and the first signed release build are not claimed as independently verified here.

## Not covered by CI

CI does not install APKs on physical Android devices, validate Tor bootstrap or each bridge/pluggable transport, test real Wi-Fi/cellular handover, perform external gateway packet capture, prove DNS/IPv4/IPv6 leak resistance, prove app-level Guard/Panic Wipe against root/forensic access, or perform a complete SBOM generation/transitive license audit.

A green CI result is necessary build evidence, not device acceptance or a no-leak certification.
