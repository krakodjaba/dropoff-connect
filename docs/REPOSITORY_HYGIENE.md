# Repository hygiene and CI data handling

## Repository contents

Commit source code, required pinned runtime dependencies, build configuration,
license texts, SBOM inputs, and documentation only. Do not commit machine-specific
configuration, credentials, signing material, ADB identity files, logs, diagnostics,
packet captures, generated APKs, local archives, or build directories.

The root .gitignore excludes common local-only files. It is a safety net, not a
secret scanner: review staged changes before every commit.

## Android device diagnostics

Device diagnostics are opt-in and must be run manually by a maintainer:

~~~powershell
.\scripts\collect-device-logs.ps1
~~~

The collector reads device properties, package/service state, connectivity state,
process information, and selected logcat buffers. These outputs may contain device
identifiers, network metadata, installed-app context, process identifiers, and
application data. Treat .build/device-diagnostics as sensitive. Inspect and redact
it before sharing. Do not upload it as a CI artifact or commit it.

The standard CI workflow does not connect to ADB, collect device logs, or upload
device diagnostics.

## CI artifacts and local retention

The standard CI workflow uploads only the Debug APK, its SHA-256 checksum, and a
minimal manifest containing repository, commit, workflow run, attempt, and UTC
build time. Artifact retention is seven days.

The Windows runner keeps only the five newest local Debug build directories under
the runner account profile. Each contains the APK, checksum, and minimal manifest.
Source archives, unit-test reports, native intermediate libraries, SDK paths,
runner names, and device diagnostics are not copied into the local build cache or
CI artifact.

## Runner isolation

A self-hosted runner executes repository-controlled build scripts with the
permissions of its runner account. Use a dedicated, unprivileged Windows account
or disposable VM; do not run the runner under a personal administrator account.
Do not store browser profiles, personal documents, SSH keys, ADB private keys,
or unrelated credentials in the runner account. Keep production signing secrets
scoped to the protected production environment and production workflow only.

## Signing material

Never commit PKCS12/JKS keystores, private keys, passwords, or signing backups.
The production keystore is supplied to the release workflow as a GitHub Actions
secret, materialized temporarily under the runner temporary directory, and
removed by the workflow cleanup step. Keep independent encrypted offline backups
outside the repository and outside CI artifacts.

## History and already-uploaded data

Removing a file from the current branch does not erase it from prior Git commits,
forks, clones, GitHub caches, Actions logs, or previously uploaded artifacts.
If sensitive material was committed or uploaded, remove the corresponding
artifacts/logs separately and rotate any credential that may have been exposed.
History rewriting is a separate, disruptive operation and should be performed
only after preserving a clean source snapshot and coordinating all clones.
