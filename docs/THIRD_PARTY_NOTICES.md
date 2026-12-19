# Известные сторонние компоненты и уведомления

Обновлено: 19 декабря 2026 года.

**Область документа: информационная и неполная. Полный SBOM и полный транзитивный аудит лицензий не заявляются.**

Документ фиксирует известные runtime-компоненты и прямые зависимости по текущей Gradle-конфигурации и сохранённым upstream notices. Он не является юридическим заключением и не доказывает, что все транзитивные crates, Go modules, AAR payloads и native dependencies были исчерпывающе проверены.

Автоматическая генерация SBOM, транзитивный license inventory и связанные blocking approval gates не входят в PR validation, main CI или production release. В репозитории сохраняются известные source pins, dependency declarations, доступные lock/source metadata и LICENSE/NOTICE.

## 1. Встроенные runtime-компоненты

| Компонент | Версия / pin | Назначение | Известная upstream license |
|---|---|---|---|
| libXray Android wrapper | v26.11.9; SHA-256 bundled AAR закреплён в Gradle | Android/JNI wrapper для Xray | MIT |
| Xray-core | v26.11.9; pinned source commit в каталоге licenses | Proxy engine и routing | MPL-2.0 |
| Arti | 2.9.0; ARM64 Android executable | Tor runtime | Apache-2.0 OR MIT |
| Lyrebird | 0.10.1; ARM64 Android executable | Tor pluggable transports: obfs4, Snowflake, WebTunnel | В upstream source tree присутствуют BSD-2-Clause и BSD-3-Clause notices |

MIT для libXray не заменяет MPL-2.0 для Xray-core. Release workflow готовит source archive точного Xray-core commit, закреплённого в репозитории, и включает соответствующие notices.

Dual-license declaration верхнего уровня Arti не доказывает лицензию каждого feature-resolved транзитивного crate. Известные notices Lyrebird не доказывают, что каждый транзитивный Go module независимо проаудирован. Полнота этих dependency graphs не заявляется.

## 2. Прямые Android-зависимости

Версии соответствуют текущему app/build.gradle.kts и корневым Gradle plugin declarations.

| Зависимость | Версия | Scope | Известная лицензия |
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
| JUnit | 4.13.2 | testImplementation only | EPL-1.0 |
| org.json | 20261213 | testImplementation only | Public Domain declaration in upstream metadata |

Версии Compose UI, Foundation, Material и Material3 выравниваются через Compose BOM, а не закрепляются отдельно в app module. Test-only зависимости не должны попадать в production APK при текущих Gradle scopes.

## 3. Build tools и target

| Параметр | Текущая конфигурация |
|---|---|
| Gradle Wrapper | 9.9.4; distribution SHA-256 закреплён |
| Android Gradle Plugin | 9.5.3 |
| Kotlin Compose plugin | 2.5.0 |
| JDK для CI/release | 21 |
| Android SDK compile platform | API 37.1 |
| Android minimum / target | API 28 / API 36 |
| Native ABI | Только ARM64 |

NDK, Rust и Go нужны только для намеренной пересборки native-компонентов. Для обычной упаковки с проверенными бинарниками они не требуются.

## 4. Граница first-party лицензии

Корневой LICENSE — Apache License 2.0 и применяется только к first-party файлам, права на которые принадлежат проекту. Он не меняет лицензии libXray, Xray-core, Arti, Lyrebird, AndroidX, Kotlin или другого стороннего кода.

При распространении приложения необходимо сохранять применимые upstream copyright и license notices. В частности, нужно сохранять MPL-2.0 source-delivery materials для Xray-core. Release workflow прикладывает pinned Xray-core source archive и notices bundle.

## 5. SBOM и раскрытие ограничений аудита

Проект намеренно не генерирует SBOM и не блокирует релизы из-за отсутствия exhaustive transitive license inventory. Эта политика не удаляет dependency declarations, source pins, lock/source metadata или известные LICENSE/NOTICE.

Полный аудит лицензий зависимостей не выполнялся и не заявляется. Приведённая информация — best-effort перечень известных прямых зависимостей и встроенных runtime-компонентов. Получателям следует проверять точную ревизию исходников и upstream materials под собственные требования распространения.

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
