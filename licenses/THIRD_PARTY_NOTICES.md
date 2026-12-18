# DROP//OFF Connect — Third-Party Notices

This document identifies the principal third-party components distributed with DROP//OFF Connect. The complete, version-specific dependency graph and component identifiers are provided in the attached CycloneDX SBOM files. The accompanying notices/SBOM archive contains the license texts and per-artifact inventory used for the corresponding build.

The project’s first-party source code is licensed under Apache License 2.0; the first-party license text is included with the release as `DROP-OFF-LICENSE-Apache-2.0.txt`. That license does not replace or relicense third-party components. Each third-party component remains subject to its own license terms.

## Principal bundled components

| Component | Version | Purpose | License / notice |
|---|---:|---|---|
| Arti | 2.9.0 | Tor client runtime | Upstream dual-licensed under Apache-2.0 OR MIT. See the exact license texts and the release-specific license review in the accompanying notices/SBOM archive. [Upstream project](https://gitlab.torproject.org/tpo/core/arti). |
| Lyrebird | 0.10.1 | Tor pluggable transports (including obfs4, Snowflake and WebTunnel) | The upstream module tree contains BSD-2-Clause and BSD-3-Clause notice blocks. Both notices are retained in the accompanying archive. [Upstream project](https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird). |
| libXray | v26.11.9 | Xray runtime library for Android | MIT license text is included in the notices archive. The exact AAR digest and embedded native payload inventory are recorded in the attached SBOM/evidence. |
| Xray-core | v26.11.9 | Proxy and transport core | MPL-2.0. The corresponding pinned upstream source archive and checksum are distributed with the release. [Upstream project](https://github.com/XTLS/Xray-core). |

## Complete dependency inventory

The attached release assets include:

- `gradle-runtime.cdx.json` — CycloneDX 1.6 inventory scoped to the Android `releaseRuntimeClasspath`.
- `native-transitive.cdx.json` — CycloneDX 1.6 inventory for Arti, Lyrebird and the inspected libXray native payloads.
- `dropoff-open-source-notices-and-sbom.zip` — transitive license inventories, extracted upstream LICENSE/NOTICE/COPYING texts, review evidence and the corresponding SBOMs.
- `SHA256SUMS.txt` and `BUILD-MANIFEST.txt` — checksums, source commit, version, workflow run and signing-certificate fingerprint.

The exact versions, package identifiers, source pins, artifact hashes and license expressions for the specific build are defined by those attached files. Components not fully identifiable from binary metadata are explicitly recorded as unresolved in the SBOM/review evidence; they must not be treated as implicitly approved.

## Source and modification notices

Where required by the applicable license, the release includes the corresponding license text and source offer/archive. In particular, the pinned Xray-core source archive is supplied alongside its MPL-2.0 notice. Review the included license texts for the applicable conditions on modification, redistribution and source availability.

This notice document is informational and is not, by itself, a license approval. Redistribution is permitted only for the exact signed build whose attached SBOM, notices archive and human approval evidence match the release manifest and checksums.