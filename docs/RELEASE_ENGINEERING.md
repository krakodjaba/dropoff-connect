# Build, signing and release engineering

The production tag workflow is already present. The first signed release run remains the operational acceptance test.

## 1. Build matrix

| Trigger | Workflow | Runner | Output |
|---|---|---|---|
| PR targeting \`main\` | \`.github/workflows/release-pr-validation.yml\` | GitHub-hosted Ubuntu | PowerShell syntax validation and Debug APK build |
| Push to \`main\` | \`.github/workflows/android-ci.yml\` | Self-hosted Windows x64 runner \`TWS-Connect\` | Unit tests, Debug APK, native integrity and CI artifact |
| Push of protected \`v*\` tag | \`.github/workflows/android-release.yml\` | Self-hosted Windows x64 runner, \`production\` environment | Production-signed Release APK and GitHub Release |

The trusted main CI runner is persistent and must remain isolated from personal files and unrelated workloads. PR code is validated on GitHub-hosted infrastructure. Do not add untrusted PR execution to the persistent self-hosted runner.

## 2. Local Debug build

Requirements: Windows 10/11 x64, JDK 21, Android SDK Platform API 37.1 and Platform Tools, and internet access for uncached Gradle distributions/dependencies.

    .\scripts\build-ui.ps1

This script runs unit tests, assembles Debug APK and verifies the pinned Arti/Lyrebird native payload. Gradle also verifies the bundled libXray AAR. The normal packaging path uses checked-in/pinned ARM64 binaries; rebuilding Arti or Lyrebird intentionally requires native toolchains.

## 3. Production signing identity

The app uses a stable production PKCS12 keystore. Do not generate a new key for every release: Android rejects an in-place update if the signing certificate changes for the same application ID.

The release workflow expects these environment-scoped secrets in GitHub Settings → Environments → production:

| Secret | Purpose |
|---|---|
| \`DROP_OFF_KEYSTORE_BASE64\` | Base64-encoded PKCS12 keystore |
| \`DROP_OFF_KEYSTORE_PASSWORD\` | Keystore password |
| \`DROP_OFF_KEY_ALIAS\` | Signing key alias |
| \`DROP_OFF_KEY_PASSWORD\` | Private-key password |
| \`DROP_OFF_SIGNING_CERT_SHA256\` | Expected SHA-256 fingerprint of signing certificate |

The private keystore is materialized only in runner \`RUNNER_TEMP\`. Gradle receives the file path and signing variables through the job environment. The workflow checks the APK signature and compares the signer fingerprint to the pinned secret. The temporary keystore is deleted in an always-run cleanup step.

A bootstrap script exists at \`scripts/setup-release-signing.ps1\`. It creates a new key and uploads secrets with GitHub CLI. **Do not rerun it if the permanent production keystore already exists.** Choosing a new directory can create a different signing identity. Keep at least two encrypted offline backups of the PKCS12 file and its password. GitHub Secrets are not a backup.

Secret values are not readable through the repository API. A successful production release run is the definitive operational check that environment, runner and secrets are correctly configured.

## 4. GitHub environment and tag protection

The release job declares GitHub Actions environment \`production\`. Its environment-scoped secrets are not available to PR validation or ordinary main CI.

The repository has an active tag ruleset named **Protect production version tags** for \`refs/tags/v*\`. It blocks tag deletion, updates and non-fast-forward changes. Tags are immutable release references; do not move or reuse a published version tag.

Before the first release, verify in repository Settings → Environments → production that the environment exists, contains the five secrets above, deployment restrictions allow intended \`v*\` release tags, runner access matches project policy, and the signing keystore/password have encrypted offline backups.

The connector cannot inspect secret values. Never paste them into Issues, PRs, logs or chat.

## 5. Version and tag rules

Gradle defines the app version in \`app/build.gradle.kts\`. The tag must be exactly \`v\` followed by \`versionName\`.

Current candidate:

    versionName = 0.4.0-p4.3.0-runtime-recovery
    release tag = v0.4.0-p4.3.0-runtime-recovery

This is a prerelease candidate, not a stable \`v0.4.0\` release. Do not tag it until device acceptance and the publication checklist are complete.

A release tag must point to the exact current \`main\` commit. If \`main\` advances after tag creation, the workflow rejects the tag. Create the tag only after all main CI checks are green and the source commit is frozen for release.

Example procedure after approval:

    git checkout main
    git pull --ff-only origin main
    git status --short
    git rev-parse HEAD
    git tag -a v0.4.0-p4.3.0-runtime-recovery -m "DROP//OFF Connect 0.4.0-p4.3.0-runtime-recovery"
    git push origin v0.4.0-p4.3.0-runtime-recovery

Do not run this example until the candidate is approved for release.

## 6. Release workflow

Workflow: \`.github/workflows/android-release.yml\`.

It starts only on a pushed \`v*\` tag; checks tag format/protection, exact current main commit and Gradle versionName; verifies JDK 21 and Android SDK Platform API 37.1; prepares the pinned Xray-core source archive and notices; materializes the PKCS12 keystore in runner temp; runs unit tests and Release build; verifies native payload in the APK; verifies APK signature with \`apksigner\`; compares signer certificate SHA-256; creates checksum files, build manifest and source/notices assets; creates a draft GitHub Release, uploads assets and publishes it; then removes temporary signing material.

Gradle Release packaging fails closed if signing environment variables or the keystore file are absent. An unsigned Release APK must not be produced.

## 7. Expected release assets

- \`dropoff-connect-release.apk\` — production-signed APK;
- \`dropoff-connect-release.apk.sha256\` and \`SHA256SUMS.txt\`;
- \`BUILD-MANIFEST.txt\` — repository, tag, version, source commit, signing fingerprint and workflow run;
- \`dropoff-connect-source.zip\`;
- \`THIRD_PARTY_NOTICES.md\` and first-party license text;
- pinned Xray-core MPL-2.0 source archive and checksum.

Debug APKs are not uploaded to production Releases.

## 8. SBOM and license inventory policy

Automated SBOM generation, transitive license inventories and related blocking approval gates are intentionally absent from PR validation, main CI and production release. The project does not claim a complete SBOM or complete transitive dependency license audit.

The repository retains dependency declarations/versions, wrapper configuration, available lock/source metadata, native/AAR hash pins, source files and known LICENSE/NOTICE materials. The pinned Xray-core source-delivery step remains. These materials are not an exhaustive dependency audit.

## 9. Release safety rules

- Never commit a keystore, private key, signing password or signing properties.
- Never upload private signing material as a workflow artifact or release asset.
- Never rotate the signing key without an explicit Android update/migration plan.
- Never reuse, move or delete a protected release tag.
- Never publish a Debug APK as a production build.
- Never create a version tag before main CI and device acceptance are complete.
- Never describe green CI as proof of leak-free behavior.
