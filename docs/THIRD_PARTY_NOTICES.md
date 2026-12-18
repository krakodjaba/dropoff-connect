# Реестр сторонних компонентов и лицензий

Дата проверки: 19 декабря 2026 года. Реестр составлен по зафиксированным версиям исходников DROP//OFF Mobile, build-скриптам и upstream metadata.

**Binary redistribution status: BLOCKED pending successful pipeline validation, official main-branch inventories and human license approval.**

> **Границы проверки.** Этот документ — человекочитаемый обзор, а не полный SBOM и не юридическое заключение. Полный Gradle Release runtime graph формируется CycloneDX Gradle plugin только для `releaseRuntimeClasspath`; отдельный inventory связывает каждый resolved artifact с SHA-256 и извлечёнными LICENSE/NOTICE/COPYING-файлами. Native collector строит транзитивный граф Arti, Lyrebird и libXray. Device acceptance и packet capture отложены только для первого раннего тестового prerelease; перед стабильным публичным выпуском они остаются обязательными.

`release-pr-validation.yml` должен запускать native collector на ephemeral GitHub-hosted Windows runner без секретов, затем Gradle SBOM/runtime inventory и подготовку notices bundle на ephemeral Ubuntu runner. Официальный inventory для релизного commit дополнительно генерируется вручную workflow `native-sbom.yml` на `main`. `licenses/SBOM/native-direct-components.cdx.json` остаётся только ручным direct inventory и не является полным SBOM. Генераторы создают review queue со статусом `pending-human-review`; они не утверждают лицензии и не создают release approval. Пока полный pipeline не прошёл и человек не утвердил точные digest-bound inventories, подписанный prerelease заблокирован.

## 1. Встроенные runtime-компоненты

| Компонент | Закреплённая версия / артефакт | Роль в DROP//OFF | Лицензия upstream | Что важно при распространении |
|---|---|---|---|---|
| **libXray** | v26.11.9; upstream commit `5a0f7d8d1c28b34afb5727b04b26a10f6dbac7e3`; Android AAR; SHA-256 `4ddb0608ffee6e642ab9cda056c37df0b420a6b1e2be7292de33a1a3f3ca7a9a` | JNI/Go wrapper и Android API для Xray | MIT | Сохранять copyright и текст MIT. AAR зафиксирован по версии и SHA-256. |
| **Xray-core** | v26.11.9; upstream commit `676eaf66f8f05d4d558ee7a74b4736623d3feeb9`; подтягивается libXray | Прокси-движок, реализующий VLESS/Hysteria2 и маршрутизацию | MPL-2.0 | MPL относится к исходному коду Xray-core и его модификациям. При распространении исполняемой формы должны быть выполнены условия MPL, включая доступность соответствующего исходного кода под MPL и сохранение уведомлений. Не переобозначать Xray-core как Apache-2.0 или MIT. |
| **Arti** | 2.9.0; собирается из crates.io через `cargo install --locked`; Android ARM64 PIE в `libarti.so` | Tor runtime, запускаемый как отдельный процесс | Apache-2.0 **OR** MIT | Upstream предлагает выбор одной из двух лицензий. Для реестра проекта фиксируем Apache-2.0 как выбранную ветвь лицензирования Arti; сохранить upstream copyright/license notices и лицензии crates. |
| **Lyrebird** | 0.10.1; официальный GitLab tag; pinned commit `0332f937b7406783ce894a9e2d300333a82b4790`; Android ARM64 PIE в `liblyrebird.so` | Tor pluggable transports: obfs4, Snowflake, WebTunnel | BSD-2-Clause и BSD-3-Clause notices присутствуют в module tree | Сохранить оба copyright-блока: Tor Project (BSD-2-Clause) и Go Authors (BSD-3-Clause); inventory должен содержать main module и все resolved Go modules. |

**Arti feature-level license risk:** верхнеуровневая лицензия crate Arti не доказывает, что все включённые crates имеют ту же лицензию. В upstream ecosystem существуют optional crates `equix`/`hashx` с LGPL-3.0-only metadata. Release reviewer обязан проверить фактический `cargo metadata` graph, feature resolution и generated CycloneDX для Arti 2.9.0. Если LGPL-covered crates присутствуют в shipped graph, их лицензии, исходный код и соответствующий compliance path должны быть включены; отсутствие этих crates нельзя предполагать по одной верхнеуровневой лицензии. См. [Arti upstream repository](https://gitlab.torproject.org/tpo/core/arti), [equix package metadata](https://docs.rs/crate/equix/latest), [Arti crate feature docs](https://docs.rs/arti/2.9.0/arti/).

**Lyrebird module license evidence:** pkg.go.dev reports both BSD-2-Clause and BSD-3-Clause terms in the module tree. Its license page attributes the BSD-2-Clause block to The Tor Project and the BSD-3-Clause block to The Go Authors. Preserve both notices from the pinned source commit and review the exact source files. See [pkg.go.dev module metadata](https://pkg.go.dev/gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird).

| **Lyrebird** | 0.10.1; официальный GitLab tag; pinned commit `0332f937b7406783ce894a9e2d300333a82b4790`; Android ARM64 PIE в `liblyrebird.so` | Tor pluggable transports: obfs4, Snowflake, WebTunnel | BSD-2-Clause и BSD-3-Clause notices присутствуют в module tree | Сохранить оба copyright-блока: Tor Project (BSD-2-Clause) и Go Authors (BSD-3-Clause); inventory должен содержать main module и все resolved Go modules. |

### Важные детали Xray/libXray

- В проект включён не только абстрактный API: в APK поставляется libXray AAR, содержащий runtime-код Xray.
- Upstream libXray указывает MIT для самого wrapper и сообщает, что он оборачивает Xray-core. README upstream описывает pin Xray-core по версии.
- Xray-core отдельно лицензирован по MPL-2.0. MIT-лицензия wrapper не отменяет MPL-обязательства кода Xray-core.
- Для libXray v26.11.9 upstream build metadata указывает Xray-core v26.11.9. Проверенные upstream tag commits: libXray `5a0f7d8d1c28b34afb5727b04b26a10f6dbac7e3`, Xray-core `676eaf66f8f05d4d558ee7a74b4736623d3feeb9`. При обновлении libXray эту пару необходимо перепроверять по release source/build metadata. Для соблюдения MPL нужно предоставлять исходную форму покрытого MPL-кода получателям бинарного приложения на условиях MPL.
- libXray archive и AAR закреплены в Gradle SHA-256. Это контроль целостности артефакта, но не замена SBOM или license notices.

## 2. Прямые Android-зависимости

Версии указаны по `app/build.gradle.kts`. Scope важен: test-only библиотеки не входят в обычный APK, если не меняется конфигурация сборки.

| Зависимость | Зафиксированная версия | Scope / назначение | Лицензия |
|---|---:|---|---|
| AndroidX Activity Compose | 1.13.0 | Runtime UI | Apache-2.0 |
| AndroidX Activity KTX | 1.13.0 | Runtime | Apache-2.0 |
| AndroidX Core KTX | 1.19.1 | Runtime | Apache-2.0 |
| AndroidX Lifecycle Runtime KTX | 2.11.1 | Runtime | Apache-2.0 |
| AndroidX Lifecycle ViewModel KTX | 2.11.1 | Runtime | Apache-2.0 |
| AndroidX Lifecycle ViewModel Compose | 2.11.1 | Runtime UI | Apache-2.0 |
| Jetpack Compose BOM / UI / Foundation / Material / Material3 / Material Icons Core | BOM 2026.12.00; версии артефактов задаёт BOM | Runtime UI | Apache-2.0 |
| Kotlin / Kotlin Compose Gradle plugin | 2.4.10 | Язык, compiler/plugin | Apache-2.0 |
| kotlinx.coroutines-android | 1.10.2 | Runtime concurrency | Apache-2.0 |
| ZXing core | 3.5.4 | Runtime QR encode/decode | Apache-2.0 |
| JUnit | 4.13.2 | `testImplementation`, только тесты | EPL-1.0 |
| org.json | 20250517 | `testImplementation`, только тесты | Public Domain по POM upstream |

AndroidX/Jetpack, Kotlin, coroutines и ZXing распространяются под Apache-2.0. JUnit 4.13.2 находится в test scope и лицензирован EPL-1.0; это не означает, что приложение целиком подпадает под EPL. org.json также указан только в test scope; POM версии 20250517 обозначает Public Domain.

## 3. Инструменты сборки

| Инструмент | Версия / pin | Назначение | Лицензия / примечание |
|---|---|---|---|
| Gradle Wrapper | 9.9.4; distribution SHA-256 закреплён в `gradle-wrapper.properties` | Build system | Apache-2.0; build-time, не runtime-компонент APK |
| CycloneDX Gradle plugin | 3.6.1 | Генерация resolved dependency SBOM | Apache-2.0; build-time only |
| Android Gradle Plugin | 9.5.0 | Android build plugin | Apache-2.0; build-time |
| Kotlin Gradle plugin | 2.4.10 | Компиляция Kotlin/Compose | Apache-2.0; build-time |
| Go toolchain | 1.27.3; архив SHA-256 закреплён в native collector и проверяется до распаковки | SBOM Lyrebird и build | Go распространяется под BSD-style license; build-time; версия и архивный digest записываются в native manifest |
| Rust toolchain / Cargo | Stable toolchain runner; точные `rustc` и `cargo` версии записываются в native manifest | SBOM Arti и build | Rust toolchain dual MIT/Apache-2.0; build-time; toolchain version recorded, но не pinned |
| Android NDK | 28.0.13004108 в release validation/build environment | Native cross-compilation | Состав NDK/LLVM и его notices учитываются в build environment; NDK не включается в APK |

Build-time инструменты отделены от кода и библиотек, поставляемых конечному пользователю. Их лицензии не становятся лицензиями приложения только из-за использования при сборке, но их точные версии и provenance следует фиксировать для воспроизводимости.

## 4. Принятая лицензия исходного кода DROP//OFF

**Принятое решение: Apache License 2.0 для собственных исходников DROP//OFF Mobile.** Полный текст добавлен в корневой `LICENSE`. Эта лицензия применяется только к файлам, права на которые принадлежат правообладателям проекта и которые действительно распространяются на этих условиях; она не распространяется на сторонние runtime-компоненты.

Обоснование:

1. Apache-2.0 — permissive-лицензия, подходящая для проекта, который хочет принимать внешние контрибьюции, форки и коммерческое повторное использование.
2. Она содержит явный патентный grant от контрибьюторов и патентное прекращение при определённых патентных исках.
3. Она совместима с распространением отдельными компонентами под MIT, BSD-3-Clause, Apache-2.0 OR MIT и MPL-2.0: каждый сторонний компонент продолжает распространяться под своей лицензией.
4. Она не требует автоматически переводить весь DROP//OFF под MPL только потому, что приложение поставляется вместе с Xray-core. MPL-2.0 остаётся применимой к покрытым ею файлам Xray-core и их модификациям.
5. Она проще для внешних разработчиков и организаций, которые могут использовать собственные файлы проекта в составе других продуктов.

Apache-2.0 **не означает**, что можно удалить чужие лицензии, не публиковать MPL-covered source или присвоить себе права на Arti/Lyrebird/Xray. Лицензия корневого проекта распространяется только на файлы, права на которые принадлежат DROP//OFF/его правообладателям.

Если владелец хочет, чтобы изменения собственных файлов проекта обязательно оставались открытыми при распространении, альтернативой будет MPL-2.0 для собственных файлов. Это более взаимная модель, но она не требуется лицензиями текущих сторонних компонентов и не является моей основной рекомендацией.

## 5. Release readiness и обязательные gates

**Текущий статус: BLOCKED.** Генераторы и release gates реализованы, но signed early-testing prerelease разрешается только после успешной проверки полного PR pipeline, генерации официальных inventories на `main`, независимого human license review и digest-bound approval. Сам факт успешной генерации SBOM не является одобрением лицензий.

### Реализовано в коде

- [x] Зафиксированы upstream tag commits libXray v26.11.9 и Xray-core v26.11.9; AAR и source archive закреплены SHA-256/commit pins.
- [x] CycloneDX Gradle plugin 3.6.1 настроен только на `releaseRuntimeClasspath`; неразрешённые runtime dependencies должны завершать генерацию ошибкой.
- [x] `collectReleaseRuntimeLicenseTexts` извлекает LICENSE/NOTICE/COPYING/UNLICENSE/COPYRIGHT/THIRD-PARTY-NOTICES/PATENTS/AL2.0/LGPL2.1/DEPENDENCIES из resolved Release runtime JAR/AAR, сохраняет artifact/file SHA-256 и копирует тексты в APK assets.
- [x] Добавлена отдельная Gradle-задача проверки полного runtime artifact set и SHA-256; APK verifier дополнительно проверяет packaged assets.
- [x] Реализован Arti collector: `cargo metadata --locked`, CycloneDX для `aarch64-linux-android` и точный feature set `tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite`; Cargo.lock и resolved graph фиксируются.
- [x] Для Lyrebird 0.10.1 закреплён immutable commit `0332f937b7406783ce894a9e2d300333a82b4790`; collector формирует Android/arm64 Go module graph и отмечает main module.
- [x] Реализована проверка libXray AAR: pinned SHA-256, inventory shipped `arm64-v8a` payloads, Go build metadata/version/target и отдельная фиксация остальных ABI.
- [x] Native manifest фиксирует версии Rust/Cargo/Go, Go archive SHA-256, SBOM generators, upstream source pins и binary/AAR hashes.
- [x] Release gate проверяет SBOM/inventory digests, однозначное соответствие review queue компонентам, лицензионные тексты и root-level copies по SHA-256, first-party Apache-2.0 и human approval.
- [x] Подготовка notices bundle включает Gradle/native SBOM, license inventories, third-party notices и pinned Xray-core MPL source archive с checksum.
- [x] В APK добавлен экран «Открытые лицензии»; тексты LICENSE/NOTICE включаются в assets и проверяются после packaging.

### Осталось до signed early-testing prerelease

- [ ] Успешно пройти `release-pr-validation.yml`: native collector на ephemeral Windows runner, Gradle runtime SBOM/inventory/hash checks и notices-bundle preparation. Артефакты PR — validation evidence, не release approval.
- [ ] После merge сгенерировать официальный native inventory на `main` через `native-sbom.yml` и сохранить generated SBOM, review queue, inventories и upstream license texts в репозитории.
- [ ] Проверить фактический Arti feature-resolved graph, включая наличие/отсутствие LGPL-3.0-only `equix`/`hashx`; при наличии выполнить соответствующие LGPL obligations.
- [ ] Проверить все Lyrebird Go modules и оба BSD copyright block по exact source files; проверить opaque libXray native payloads и все компоненты без license metadata.
- [ ] Проверить каждый Release runtime component без embedded license file по upstream POM/source и зафиксировать обоснование.
- [ ] Завершить human review: `native-license-review.json` должен иметь `status: approved`, нулевые unknown/unapproved counts и решения по каждому компоненту.
- [ ] Создать `licenses/RELEASE_APPROVED.md` с реальными reviewer identity и точными SBOM/review/inventory SHA-256. Никакие approval-файлы не генерируются автоматически.
- [ ] Проверить готовый notices bundle и MPL-2.0 source delivery для Xray-core; подтвердить copyright notices first-party и third-party компонентов.
- [ ] При необходимости дополнить экран «Открытые лицензии» полными версиями, copyright и upstream-ссылками; это отдельный UX-пункт, не замена внешнему notices bundle.

Device acceptance и packet capture отложены только для первого раннего тестового prerelease. Перед стабильным публичным выпуском они обязательны.

## 6. Проверенные upstream-источники

- libXray (MIT): https://github.com/XTLS/libXray
- libXray LICENSE: https://github.com/XTLS/libXray/blob/main/LICENSE
- libXray README/build notes: https://github.com/XTLS/libXray/blob/main/README.md
- Xray-core LICENSE (MPL-2.0): https://github.com/XTLS/Xray-core/blob/main/LICENSE
- Arti: https://gitlab.torproject.org/tpo/core/arti
- Arti license metadata (Apache-2.0 OR MIT): https://formulae.brew.sh/formula/arti
- Lyrebird official source: https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird
- Lyrebird Android packaging metadata (BSD-3-Clause): https://central.sonatype.com/artifact/org.briarproject/lyrebird-android
- Lyrebird Go module metadata (BSD-2-Clause and BSD-3-Clause dependencies): https://pkg.go.dev/gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird
- AndroidX: https://github.com/androidx/androidx
- Kotlin: https://github.com/JetBrains/kotlin
- kotlinx.coroutines: https://github.com/Kotlin/kotlinx.coroutines
- ZXing: https://github.com/zxing/zxing
- JUnit 4.13.2: https://central.sonatype.com/artifact/junit/junit/4.13.2
- org.json 20250517: https://central.sonatype.com/artifact/org.json/json/20250517
- Gradle: https://github.com/gradle/gradle
