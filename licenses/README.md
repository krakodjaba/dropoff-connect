# Third-party license bundle status

`THIRD_PARTY_NOTICES.md` is the public, release-facing notice document. The detailed engineering register and outstanding release checklist live in `docs/THIRD_PARTY_NOTICES.md` and are not copied into release assets.

**Binary redistribution status: release-specific.** A signed binary may be distributed only when `RELEASE_APPROVED.md` binds the exact generated SBOM, review decisions and license inventories, and the release verifier passes.

## Existing source pins

- `libXray-MIT.txt` — upstream MIT license text for the libXray wrapper.
- `Xray-core-MPL-2.0.txt` — MPL-2.0 license text for Xray-core.
- `SBOM/native-direct-components.cdx.json` — manually curated direct-component inventory only.
- `xray-core-source.commit` — exact Xray-core source commit to be attached to a future release.

The root `LICENSE` applies only to first-party DROP//OFF files. It does not relicense third-party components.

## Native inventory workflow

Run **Actions → Native SBOM and License Inventory → Run workflow** on `main` to generate the official combined artifact for the release commit. This workflow runs both the native collector and the Gradle `releaseRuntimeClasspath` CycloneDX/license inventory, then uploads the complete `licenses/` tree. The trusted `android-ci.yml` main-branch build also generates the Gradle SBOM and inventory. Before merge, `release-pr-validation.yml` runs on an ephemeral GitHub-hosted Ubuntu runner with no secrets: it validates release scripts, builds Debug, and verifies the Gradle runtime SBOM/license inventory. It deliberately does not run the native collector; PR artifacts are validation evidence only and are not release approval.

1. Resolves Arti 2.9.0 for the exact Android target and feature set with a pinned CycloneDX Cargo generator.
2. Resolves the Lyrebird 0.10.1 Android/arm64 application graph and captures the immutable official Tor Project source commit.
3. Verifies and inspects the exact pinned libXray AAR, inventories every embedded native object, and uses Go build metadata where available.
4. Produces an aggregate native CycloneDX document, preserves per-component license evidence, and stages exact upstream license texts for review.

The workflow is analysis-only: it does not replace the pinned runtime binaries or modify the app's runtime behavior. Commit the generated native SBOM, Gradle SBOM, both license inventories, review queue and upstream license texts to `licenses/SBOM/` before creating `RELEASE_APPROVED.md`. The tag workflow consumes these committed files and verifies that the resolved Release artifacts still match the approved inventory; it does not regenerate the Gradle SBOM. Do not copy a generated report into the release tree and mark it approved without inspecting its source evidence.

## Mandatory human review

- For Arti, verify the actual feature-resolved crate graph. The package-level `Apache-2.0 OR MIT` expression does not establish that every crate uses the same license. Specifically investigate whether optional LGPL-3.0-only crates such as `equix` or `hashx` occur in the resolved graph and whether they are linked into the shipped executable.
- For Lyrebird, review every Go module and its license evidence against the exact module source. Preserve Tor Project BSD-2-Clause and Go Authors BSD-3-Clause notices where applicable; do not infer a single license for the whole module tree.
- For libXray, inspect every AAR native payload. The wrapper's MIT license does not replace Xray-core's MPL-2.0 requirements. Keep the exact pinned Xray-core source archive available to recipients.
- For every component with missing/ambiguous evidence, establish source provenance and applicable license text. Unknown components must not be silently treated as permissive.
- Verify that all required license texts and notices are present in the in-app open-source license assets and the external notices bundle.

The generated `SBOM/native-license-review.json` deliberately starts with `status: pending-human-review`. The release verifier accepts declared licenses or detected license evidence as inventory input, but still requires the review report to be explicitly approved with zero unknown/unapproved components and a separate human-reviewed `RELEASE_APPROVED.md`.

## Release policy

Device acceptance and packet-capture testing are deferred for the first signed early-testing prerelease. This does not waive native SBOM or license compliance. No signed prerelease is authorized until the inventory, license texts/notices and human review are complete.

See `docs/THIRD_PARTY_NOTICES.md` and `docs/PRODUCTION_RELEASE.md`.


## Required human approval format

After inspecting the generated native SBOM, the exact upstream license texts, Go module license inventory, embedded native payloads and Gradle runtime SBOM, the reviewer must update both:

- `licenses/SBOM/native-license-review.json`: set `status` to `approved`, explicitly set `unapprovedLicenseCount` to numeric `0`, and mark each non-file component `approved`. Keep file-only runtime artifacts as `not-applicable` only when their `dropoff:license-scope` property explains where their licensing obligations are represented.
- `licenses/RELEASE_APPROVED.md`: record the exact digests being approved. The release gate rejects approvals that are not bound to the current SBOM contents.

Minimum approval document fields:

```text
Decision: APPROVED
Reviewer: <real reviewer identity>
Unknown license count: 0
Unapproved license count: 0
Native SBOM SHA-256: <64 lowercase hex characters>
Native license review SHA-256: <64 lowercase hex characters>
Gradle SBOM SHA-256: <64 lowercase hex characters>
Arti license inventory SHA-256: <64 lowercase hex characters>
Lyrebird license inventory SHA-256: <64 lowercase hex characters>
Gradle runtime license inventory SHA-256: <64 lowercase hex characters>
Gradle artifacts without embedded license files: <exact integer from generated inventory>
Xray-core exact MPL source attached to release: yes
```

Do not create this approval document before the inventory has been generated and independently reviewed. A changed SBOM requires a new review and approval.
