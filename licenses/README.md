# Third-party license materials

This directory retains the first-party and third-party license texts, notices, and upstream source pins used by DROP//OFF Connect.

## Distribution materials

- `THIRD_PARTY_NOTICES.md` — public-facing summary of known third-party components and notices.
- `libXray-MIT.txt` — MIT license text associated with the libXray wrapper.
- `Xray-core-MPL-2.0.txt` — MPL-2.0 license text for Xray-core.
- `xray-core-source.commit` — exact Xray-core source commit used by the release source-delivery step.
- Other checked-in LICENSE/NOTICE/COPYING files — retained as upstream materials where present.

The root `LICENSE` applies only to first-party DROP//OFF files. It does not relicense third-party components.

## Build and release policy

The default Android CI, pull-request validation, and production release workflow do not generate or verify SBOMs or dependency license inventories. These are not release prerequisites. The repository intentionally does not maintain an automated SBOM/license inventory pipeline.

Release packaging includes the checked-in first-party LICENSE, third-party notices, relevant checked-in license texts, and the pinned Xray-core source archive with a SHA-256 checksum. The source archive supports the applicable MPL-2.0 source-delivery obligation. Packaging does not assert that every transitive dependency has been exhaustively audited.

## Scope and disclosure

No complete dependency license audit has been performed. No complete SBOM, exhaustive transitive license inventory, or human-reviewed license approval is claimed by this repository or its release workflow.

Dependency versions, Gradle declarations, Gradle wrapper configuration, Cargo.lock, Go module metadata/source pins, binary/AAR SHA-256 pins, and checked-in source remain available for independent inspection. Known component summaries in `docs/THIRD_PARTY_NOTICES.md` are informational and non-exhaustive; they are not a complete audit or legal opinion.
