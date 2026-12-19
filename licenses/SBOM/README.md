# Optional native dependency-analysis workspace

This directory contains an explicitly partial, manually curated direct-component CycloneDX document and documentation for the optional native analysis tooling.

**This is not a complete SBOM or a completed license audit.** The default Android CI, PR validation, and production release workflow do not generate or verify SBOMs or transitive license inventories. No generated inventory, review queue, or approval document is a release prerequisite.

## Optional analysis

The manually dispatched workflow `.github/workflows/native-sbom.yml` can run `scripts/collect-native-sbom.ps1` on trusted `main` for independent research. It analyzes pinned native source inputs and emits an artifact for inspection. It does not generate the Gradle runtime SBOM, does not approve license obligations, and does not influence release publication.

The collector currently targets these known native inputs:

- **Arti 2.9.0** — resolves the Android `aarch64-linux-android` Cargo graph for the configured feature set.
- **Lyrebird 0.10.1** — resolves the Android/arm64 Go module graph and records the pinned Tor Project source commit.
- **libXray AAR v26.11.9** — checks the pinned AAR digest and inspects native payload metadata where available.

Any output from this optional workflow is research evidence only. It may be incomplete, may require manual source-level verification, and must not be described as a complete SBOM, legal opinion, or human approval.

## Existing reference file

- `native-direct-components.cdx.json` — manually curated direct-component list only. It does not represent the complete transitive dependency graph.

Dependency declarations, versions, lock-files, source pins, upstream source links, LICENSE/NOTICE texts, and source code remain available in the repository for independent review. The production release packages checked-in notices and the pinned Xray-core MPL source archive separately from this optional analysis workspace.
