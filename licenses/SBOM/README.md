# SBOM inventory status

This directory contains separate inventories for the Android/Gradle dependency graph and native runtime components.

- `native-direct-components.cdx.json` is a manually curated direct-component inventory only.
- The release workflow generates the resolved Gradle SBOM with CycloneDX from the actual Gradle dependency graph.
- A complete native/transitive SBOM must include the resolved Arti Rust crate graph, Lyrebird Go module graph, and the contents/dependencies embedded in the pinned libXray AAR.
- The direct inventory is **not** a substitute for those transitive inventories and must not be presented as a complete SBOM.

The release gate requires a reviewed `native-transitive.cdx.json`, a `native-license-review.json` with zero unknown/unapproved licenses, and a human-reviewed `licenses/RELEASE_APPROVED.md`. These files are intentionally absent until the inventories have been generated and checked against the actual shipped binaries.
