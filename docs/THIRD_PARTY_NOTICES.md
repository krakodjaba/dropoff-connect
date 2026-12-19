# Known third-party components and notices

Updated: 19 December 2026.

**Scope: informational and non-exhaustive. No complete SBOM or full transitive dependency license audit is claimed.**

This document records known runtime components and direct dependencies from the current Gradle build configuration and retained upstream notices. It is not a legal opinion and does not prove that every transitive crate, Go module, AAR payload or native dependency has been exhaustively reviewed.

Automated SBOM generation, transitive license inventory and their blocking approval gates are not part of PR validation, main CI or production release. The repository retains known source pins, dependency declarations, available lock/source metadata and LICENSE/NOTICE materials.

## 1. Bundled runtime components

| Component | Version / pin | Role | Known upstream license |
|---|---|---|---|
| libXray Android wrapper | v26.11.9; bundled AAR SHA-256 pinned in Gradle | Android/JNI wrapper for Xray | MIT |
| Xray-core | v26.11.9; pinned source commit recorded under \`licenses/\` | Proxy engine and routing | MPL-2.0 |
| Arti | 2.9.0; ARM64 Android executable | Tor runtime | Apache-2.0 OR MIT |
| Lyrebird | 0.10.1; ARM64 Android executable | Tor pluggable transports: obfs4, Snowflake, WebTunnel | Upstream source tree includes BSD-2-Clause and BSD-3-Clause notices |

The MIT license of libXray does not replace the MPL-2.0 license of Xray-core. The release workflow prepares a source archive for the exact Xray-core commit pinned in the repository and includes relevant notices.

Arti's top-level dual-license declaration does not establish the license of every feature-resolved transitive crate. Lyrebird's known module notices do not establish that every transitive Go module has been independently audited. This document makes no claim about completeness of those dependency graphs.

## 2. Direct Android dependencies

Versions below reflect current \`app/build.gradle.kts\` and root Gradle plugin declarations.

| Dependency | Version | Scope | Known license |
|---|---:|---|---|
| Android Gradle Plugin | 9.5.3 | Build-time plugin | Apache-2.0 |
| Kotlin Compose Gradle plugin | 2.5.0 | Build-time plugin | Apache-2.0 |
| Gradle Wrapper | 9.9.4 | Build system | Apache-2.0 |
| Jetpack Compose BOM | 2026.12.00 | Runtime UI dependency alignment | Apache-2.0 |
| AndroidX Activity Compose | 1.13.0 | Runtime | Apache-2.0 |
| AndroidX Activity KTX | 1.13.0 | Runtime | Apache-2.0 |
| AndroidX Core KTX | 1.20.0 | Runtime | Apache-2.0 |
| AndroidX Lifecycle Runtime KTX | 2.11.1 | Runtime | Apache-2.0 |
| AndroidX Lifecycle ViewModel KTX | 2.11.1 | Runtime | Apache-2.0 |
| AndroidX Lifecycle ViewModel Compose | 2.11.1 | Runtime UI | Apache-2.0 |
| kotlinx.coroutines-android | 1.11.0 | Runtime | Apache-2.0 |
| ZXing Core | 3.5.4 | Runtime QR support | Apache-2.0 |
| JUnit | 4.13.2 | \`testImplementation\` only | EPL-1.0 |
| org.json | 20261213 | \`testImplementation\` only | Public Domain declaration in upstream metadata |

Compose UI, Foundation, Material and Material3 versions are aligned by the Compose BOM rather than independently pinned in the app module. Test-only dependencies are not expected in the production APK under current Gradle scopes.

## 3. Build tools and target

| Property | Current configuration |
|---|---|
| Gradle Wrapper | 9.9.4; distribution SHA-256 pinned |
| Android Gradle Plugin | 9.5.3 |
| Kotlin Compose plugin | 2.5.0 |
| JDK for CI/release | 21 |
| Android SDK compile platform | API 37.1 |
| Android minimum / target | API 28 / API 36 |
| Native ABI | ARM64 only |

NDK, Rust and Go are required only for intentional native component rebuilds. They are not required for the normal packaging path when pinned native binaries are present.

## 4. First-party license boundary

The root \`LICENSE\` is Apache License 2.0 and applies only to first-party files whose rights belong to the project. It does not relicense libXray, Xray-core, Arti, Lyrebird, AndroidX, Kotlin or other third-party code.

Retain applicable upstream copyright and license notices when redistributing the app. In particular, preserve the MPL-2.0 source-delivery materials for Xray-core. The project release workflow attaches the pinned Xray-core source archive and notices bundle.

## 5. SBOM and audit disclosure

The project intentionally does not generate or gate releases on an automated SBOM or exhaustive transitive license inventory. This policy does not remove dependency declarations, source pins, lock/source metadata or known LICENSE/NOTICE files.

No complete dependency license audit has been performed or is claimed. The information above is a best-effort summary of known direct dependencies and bundled runtime components. Recipients should inspect the exact source revision and upstream materials for their own distribution requirements.

## 6. Upstream references

- libXray: https://github.com/XTLS/libXray
- Xray-core: https://github.com/XTLS/Xray-core
- Arti: https://gitlab.torproject.org/tpo/core/arti
- Lyrebird: https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird
- AndroidX: https://github.com/androidx/androidx
- Kotlin: https://github.com/JetBrains/kotlin
- kotlinx.coroutines: https://github.com/Kotlin/kotlinx.coroutines
- ZXing: https://github.com/zxing/zxing
- Gradle: https://github.com/gradle/gradle
