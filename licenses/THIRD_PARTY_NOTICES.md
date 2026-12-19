# DROP//OFF Connect — Third-Party Notices

This document summarizes known third-party runtime components distributed with DROP//OFF Connect. It is an informational, non-exhaustive notice; it is not a complete dependency inventory, a complete SBOM, a legal opinion, or evidence that a full license audit has been performed.

The project’s first-party source code is licensed under Apache License 2.0; the first-party license text is included with the release as `DROP-OFF-LICENSE-Apache-2.0.txt`. That license does not replace or relicense third-party components. Each third-party component remains subject to its own applicable license terms.

## Known bundled components

| Component | Known version | Purpose | Upstream license information |
|---|---:|---|---|
| Arti | 2.9.0 | Tor client runtime | Upstream dual-licensed under Apache-2.0 OR MIT. See the [upstream project](https://gitlab.torproject.org/tpo/core/arti). |
| Lyrebird | 0.10.1 | Tor pluggable transports (including obfs4, Snowflake and WebTunnel) | The upstream module tree is reported to contain BSD-2-Clause and BSD-3-Clause notice blocks. See the [upstream project](https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird). |
| libXray | v26.11.9 | Xray runtime library for Android | MIT license for the wrapper. The checked-in AAR digest pins the binary artifact. |
| Xray-core | v26.11.9 | Proxy and transport core | MPL-2.0. The corresponding pinned upstream source archive and checksum are distributed with the release. See the [upstream project](https://github.com/XTLS/Xray-core). |

The versions above describe known direct runtime components only. The exact transitive Rust crate graph, Go module graph, Android runtime dependency graph, and every native payload have not been exhaustively audited here. Dependency declarations, source pins, lock-files and source code remain available in the repository for independent inspection.

## Materials included with a release

- `DROP-OFF-LICENSE-Apache-2.0.txt` — first-party project license.
- `THIRD_PARTY_NOTICES.md` — this summary of known third-party components.
- `dropoff-open-source-notices.zip` — checked-in license texts and notices.
- `xray-core-<pinned-commit>-source.zip` and its SHA-256 file — corresponding pinned Xray-core source archive for MPL-2.0 source delivery.
- `SHA256SUMS.txt` and `BUILD-MANIFEST.txt` — release checksums and build metadata.

The release workflow does not generate or verify SBOMs, does not create transitive license inventories, and does not require human approval tied to generated inventory digests. No complete license audit or complete SBOM is claimed.

## Source and modification notices

Where required by the applicable license, the release includes the corresponding license text and source offer/archive. In particular, the pinned Xray-core source archive is supplied alongside its MPL-2.0 notice. Review the included license texts for the applicable conditions on modification, redistribution and source availability.

This document is informational only. It must not be interpreted as approval of every dependency or as a representation that all transitive license obligations have been independently verified.
