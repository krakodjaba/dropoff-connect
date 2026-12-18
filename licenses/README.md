# Third-party license bundle status

**Binary redistribution status: BLOCKED.**

These files currently preserve:
- `libXray-MIT.txt` — upstream MIT license text for the libXray wrapper.
- `Xray-core-MPL-2.0.txt` — MPL-2.0 license text for Xray-core.
- `SBOM/native-direct-components.cdx.json` — manually curated direct-component inventory only.
- `xray-core-source.commit` — exact Xray-core source commit to be attached to a future release.

The root `LICENSE` applies only to first-party DROP//OFF files. It does not relicense third-party components.

## Missing before binary distribution

1. Arti 2.9.0 upstream `LICENSE-APACHE` (and preserve `LICENSE-MIT` as applicable) from the exact source release.
2. Lyrebird 0.10.1 upstream license files from the exact source tag. pkg.go.dev reports a BSD-2-Clause block attributed to The Tor Project and a BSD-3-Clause block attributed to The Go Authors in the module tree; preserve both applicable notices from the exact release source.
3. Resolved Cargo dependency graph for the exact Arti feature set. `scripts/build-arti-android.ps1` now exports `.build/native/arti-cargo-metadata.json`; verify whether optional LGPL-3.0-only crates `equix` / `hashx` are linked into the shipped executable.
4. Resolved Lyrebird Go module graph and license texts/notices for every shipped dependency. `scripts/build-pt-android.ps1` now exports `.build/native/lyrebird-go-modules.jsonstream` and `.build/native/lyrebird-go-module-graph.txt`.
5. Inventory of native code embedded in `libXray.aar`, including Xray-core and any other bundled modules.
6. Complete Gradle runtime SBOM, plus reconciliation of missing license metadata.
7. Human-reviewed `SBOM/native-transitive.cdx.json`, `SBOM/native-license-review.json` and `RELEASE_APPROVED.md`.

The tag workflow intentionally fails until the above materials are complete. Do not create the approval file merely to make CI pass.

## Xray-core MPL-2.0

The release workflow downloads source from the pinned commit in `xray-core-source.commit`, validates that its LICENSE is MPL-2.0, and attaches the exact source archive to the GitHub Release. This workflow has not yet been exercised against a published tag. The first release must verify the attached source archive and link to it in release notes.

## Packaging and app UI

The Android Gradle packaging currently excludes `META-INF/LICENSE*` and `META-INF/NOTICE*`. Therefore the final app must expose all required notices through an in-app “Open Source Licenses” screen or a license asset bundle distributed with the APK. An in-app “Открытые лицензии” viewer is now implemented and reads license assets packaged into the APK. It currently exposes only the texts already present; Arti/Lyrebird and transitive notices remain missing, so the viewer does not make the bundle complete.

See `docs/THIRD_PARTY_NOTICES.md` and `docs/PUBLICATION_CHECKLIST.md`.
