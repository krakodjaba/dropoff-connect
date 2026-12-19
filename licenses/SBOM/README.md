# SBOM inventory status

The official combined release evidence is generated on `main` by the manually dispatched workflow `.github/workflows/native-sbom.yml` on the persistent Windows runner. It runs the native collector and the Gradle Release runtime SBOM/license inventory together and uploads one complete `licenses/` artifact. The trusted `android-ci.yml` main-branch build also generates the Gradle SBOM and inventory. Before merge, `.github/workflows/release-pr-validation.yml` exercises both collectors on ephemeral GitHub-hosted Windows/Ubuntu runners with no secrets and read-only repository permissions. PR artifacts validate generation only; they are not release approval.

## Inputs and coverage

- **Arti 2.9.0** — CycloneDX Cargo generator pinned to `cargo-cyclonedx 0.5.10`; resolved for Android `aarch64-linux-android` and the exact feature set used by the native build: `tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite`.
- **Lyrebird 0.10.1** — CycloneDX GoMod generator pinned to `v1.12.0`; application graph generated for Android/arm64 with cgo enabled. The immutable Git commit resolved from the official Tor Project tag is recorded in the manifest.
- **libXray AAR v26.11.9** — the AAR is checked against its pinned SHA-256, extracted, and the shipped `arm64-v8a` native payloads are inspected. Other ABI payloads are recorded separately because the app filters packaging to arm64. Go build metadata is used to generate a binary SBOM where available; opaque arm64 native payloads are still recorded as components and remain license-review items.
- **Runtime executables** — Arti and Lyrebird binary hashes are included in the aggregate inventory. Their repository-level Git blob pins are independently checked by Gradle during APK packaging.
- **License evidence** — Go license detection is preserved as CycloneDX evidence. It is not automatically asserted as a legal conclusion.

## Generated files

- `native-transitive.cdx.json` — aggregate CycloneDX 1.6 inventory and merged dependency edges.
- `native-license-review.json` — per-component license declarations/evidence and a review queue. It is intentionally generated with `status: pending-human-review`; it is not release approval.
- `arti-native.cdx.json`, `lyrebird-native.cdx.json`, and `libxray-*.cdx.json` — source/binary-specific SBOMs retained for traceability.
- `arti-cargo-metadata.json` and `arti-crate-license-inventory.json` — path-sanitized target/feature-resolved Cargo graph and per-crate license-file hashes; absolute runner/cache paths are not exported.
- `lyrebird-module-license-inventory.json` — resolved Go module license-file hashes and missing-file status.
- `libxray-nonshipped-native-abis.txt` — hashes of AAR native objects excluded by the APK arm64 ABI filter.
- `gradle-runtime.cdx.json` — CycloneDX 1.6 SBOM scoped to the exact `releaseRuntimeClasspath` shipped in the APK.
- `gradle-runtime-license-inventory.json` — generated on `main` from `releaseRuntimeClasspath`; records each resolved artifact SHA-256 and every embedded LICENSE/NOTICE/COPYING resource copied into the APK and notices bundle. Artifacts with no embedded license file are counted and must be acknowledged in the digest-bound human approval.
- `NATIVE-SBOM-MANIFEST.txt` — Rust/Cargo and Go toolchain versions, pinned Go archive SHA-256, generator versions, source pins, binary/AAR hashes and component counts.
- `upstream-licenses/` — source license texts found in the pinned Arti/Lyrebird sources, Go module cache and libXray AAR.

The collector also stages root-package Arti and Lyrebird license files under `licenses/arti-2.9.0/` and `licenses/lyrebird-0.10.1/`. Transitive Rust crate and Go module license texts are stored under `upstream-licenses/` with an inventory mapping each file to its package/module, relative source path and SHA-256. The release verifier checks every recorded file and verifies that the root-level convenience copies are byte-identical to their digest-bound inventory entries.

## Release gate

A generated SBOM is not a license approval. Every component must be reviewed against its exact upstream source, license text, copyright notices and redistribution obligations. In particular:

- Arti's package-level `Apache-2.0 OR MIT` expression does not establish the license of every resolved crate. Optional LGPL crates must be checked against the exact feature-resolved graph.
- Go license detections are evidence with confidence limitations; verify them against source files before asserting SPDX identifiers.
- The libXray wrapper's MIT license does not replace the MPL-2.0 obligations for embedded Xray-core.
- Any opaque native binary without source/build metadata remains unresolved until its provenance and license are established.

The release gate requires every resolved Rust crate and Go module to have captured license text, verifies each copied file against its recorded SHA-256, requires `native-license-review.json` with `status: approved` and explicit zero unknown/unapproved counts, and requires a separately human-reviewed `licenses/RELEASE_APPROVED.md` bound to the exact committed native/Gradle SBOMs and all license-inventory digests. The tag workflow does not regenerate the Gradle SBOM: it verifies the committed file and confirms that the committed artifact inventory still matches the resolved Release graph. This prevents a timestamp/serial-number change during tag builds from invalidating the human approval. The collector never creates either approval.
