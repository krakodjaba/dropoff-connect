# DROP//OFF Connect — production release procedure

## Release contract

Production releases are created only by pushing a protected semantic-version tag matching the exact `versionName` in `app/build.gradle.kts`.

Example format: `v1.2.3` or `v1.2.3-rc.1`.

The workflow requires all of the following:

1. The event is a tag push matching `v*`.
2. GitHub reports the tag ref as protected (`github.ref_protected == true`).
3. The tag points to the exact current `main` commit.
4. The tag equals `v` + Gradle `versionName`.
5. JDK 21 and Android SDK Platform API 37.1 are available on `TWS-Connect`.
6. The resolved Gradle SBOM and complete reviewed native SBOM/license bundle pass the fail-closed license gate.
7. The existing production keystore is materialized only in the runner temp directory.
8. Unit tests, Release packaging, native binary integrity, APK signature and certificate fingerprint checks pass.
9. Release assets upload successfully to a draft GitHub Release. Only then is the Release published.

The first signed prerelease is intended for early device testing. Device acceptance and packet-capture testing are explicitly deferred and are not release gates for this prerelease. This does not authorize describing the application as production-validated or generally available. A later stable/public release must complete device acceptance, packet-capture, privacy and operational testing.

The production workflow does not run for pull requests. The Debug CI workflow runs on pushes to `main` and manual dispatches on `main`; it intentionally has no pull-request trigger because the configured Windows runner is persistent. It also does not run on version tags.

## One-time GitHub configuration

### 1. Protect version tags

Open **Settings → Rules → Rulesets → New ruleset → New tag ruleset**.

Configure:

- Name: `Protect production version tags`
- Enforcement status: **Active**
- Target tags: include pattern `v*`
- Rules: **Restrict updates** and **Restrict deletions**. Keep non-fast-forward protection enabled if available.
- Do **not** enable **Restrict creations** while the bypass list is empty: GitHub then permits only bypass actors to create matching tags, so nobody can create a production tag.
- If creation must be restricted to a dedicated release identity, configure that identity as a bypass actor and protect its credentials. Remember that a bypass actor can bypass the ruleset's other rules too.

The repository ruleset was verified on 18 December 2026: it is active for `refs/tags/v*`, has an empty bypass list, and enforces **Restrict updates**, **Restrict deletions** and non-fast-forward protection. **Restrict creations** is intentionally absent so the release operator can create the first version tag. The release workflow independently checks `github.ref_protected`, the exact current `main` commit and Gradle version. Do not rely on naming conventions alone.

### 2. Configure the production environment

Open **Settings → Environments → New environment** and create `production`.

Current environment policy (verified 18 December 2026):

- Required reviewers: **disabled by explicit operator decision**; no second account or manual approval is assumed.
- Deployment branches and tags: allow only tags matching `v*`.
- Administrator bypass remains enabled at the environment level; the repository tag ruleset itself has no bypass actors and blocks tag updates/deletions.
- Keep production signing secrets out of ordinary repository workflows; only the release job references them.

Store all five values as **environment secrets** under `production`, not repository-wide Actions secrets. This limits their availability to jobs that explicitly target the protected production environment.

### 3. Verify the runner

The release job uses `[self-hosted, Windows, X64]`. Confirm `TWS-Connect` is online and the runner service account has:

- JDK 21;
- Android SDK Platform API 37.1;
- Android SDK Build Tools including `apksigner`;
- network access to GitHub and the configured Gradle/Maven repositories.

The persistent runner is reserved for trusted pushes to `main` and manual dispatches explicitly run against `main`. The `android-ci.yml` workflow intentionally does not execute pull-request code on this machine. PR code is validated by `release-pr-validation.yml` on an ephemeral GitHub-hosted Ubuntu runner with read-only repository permissions and no secrets; it validates release scripts, builds the Debug variant, and generates/verifies the Gradle runtime SBOM and license inventory. It does not run the native SBOM collector. Full native inventory runs separately through the manually dispatched `native-sbom.yml` workflow on trusted `main`. The resulting evidence must be inspected, committed, and approved against exact digests before a release tag is created. Do not add a PR trigger back to the persistent self-hosted workflow. Keep the Windows service account isolated from personal files and interactive sessions.

## Production signing secrets

The workflow expects these five Actions secrets:

- `DROP_OFF_KEYSTORE_BASE64`
- `DROP_OFF_KEYSTORE_PASSWORD`
- `DROP_OFF_KEY_ALIAS`
- `DROP_OFF_KEY_PASSWORD`
- `DROP_OFF_SIGNING_CERT_SHA256`

To upload the **existing** production key (the script never generates or replaces it), use PowerShell on the machine that stores the keystore:

```powershell
gh auth login
.\scripts\upload-release-signing-secrets.ps1
```

Defaults:

- Repository: `krakodjaba/dropoff-connect`
- Keystore: `%USERPROFILE%\DROP-OFF\signing-v2\dropoff-production.p12`
- Alias: `dropoff-release`

Override parameters if the existing key uses another path or alias:

```powershell
.\scripts\upload-release-signing-secrets.ps1 -KeystorePath "C:\secure\production.p12" -KeyAlias "existing-alias"
```

The script prompts for both passwords as secure input, validates the alias, computes the DER certificate SHA-256 fingerprint and uploads the five secrets directly into the `production` environment using GitHub CLI. Never paste passwords, base64 keystore content, or private-key material into chat or source control. Keep at least two encrypted offline backups of the keystore and its passwords.

Do not run `setup-release-signing.ps1` if the production key already exists: that script is a key-generation bootstrap, not an importer.

## Release operator sequence

1. Merge the reviewed release changes into `main`.
2. Confirm all CI checks are green on the exact intended commit.
3. For an early signed prerelease, device acceptance and packet-capture checks may remain deferred. Do not describe that prerelease as generally available or production-validated.
4. Run `native-sbom.yml` manually on trusted `main`, inspect its combined artifact, and commit the generated native/Gradle SBOMs, Arti/Go/Gradle license inventories, review queue, and upstream license texts. Complete the human review and create `licenses/RELEASE_APPROVED.md` bound to the exact SBOM and inventory digests. The tag workflow verifies this committed evidence and does not regenerate SBOMs after approval.
5. Update Gradle `versionName` (and `versionCode` as required), merge that change, and wait for CI.
6. Create the tag on the exact current `main` commit. Example only:

```powershell
git fetch origin
git switch main
git pull --ff-only origin main
git tag -a v<versionName> -m "DROP//OFF Connect v<versionName>"
git push origin v<versionName>
```

Do not literally use the angle-bracket placeholder. Replace it with the exact Gradle `versionName`, prefixed by `v`.

The workflow verifies the tag/main SHA and version match. If `main` moves after tagging but before the release job validates it, the job intentionally fails; retagging requires a new reviewed release commit and a new version.

## Published assets

A successful release contains:

- `dropoff-connect-release.apk` — production-signed APK;
- `dropoff-connect-release.apk.sha256` and `SHA256SUMS.txt`;
- `BUILD-MANIFEST.txt` — source commit, version, workflow run and signer fingerprint;
- `gradle-runtime.cdx.json` and `native-transitive.cdx.json`;
- `THIRD_PARTY_NOTICES.md` and first-party license text;
- `dropoff-connect-source.zip`;
- pinned Xray-core source archive and checksum;
- `dropoff-open-source-notices-and-sbom.zip`.

The workflow creates a draft Release, uploads all assets, and publishes it only after every upload succeeds. A failed build, missing asset, invalid signature, certificate mismatch, unprotected tag or incomplete license review blocks publication.

## Current release blockers

The repository's license documentation currently marks binary redistribution as **BLOCKED**. Device acceptance is not a blocker for the first signed prerelease, but the workflow must remain blocked until the native and Gradle runtime SBOMs, Arti/Go/Gradle runtime license inventories, extracted license/NOTICE resources, approved native review queue and digest-bound human-reviewed `licenses/RELEASE_APPROVED.md` are present. The approval binds the exact SBOMs, review decisions, license inventories and the count of Gradle artifacts without embedded license files. Do not fabricate these files to make the workflow green.

No production tag or GitHub Release is created by this setup change.
