# Реестр сторонних компонентов и лицензий

Дата проверки: 18 декабря 2026 года. Реестр составлен по зафиксированным версиям в исходниках DROP//OFF Mobile, build-скриптам и метаданным upstream-проектов.

**Binary redistribution status: BLOCKED pending native inventory generation and human license review**

> **Границы проверки.** Ниже перечислены обнаруженные прямые runtime-компоненты, важные вложенные проекты, основные прямые Android-зависимости и build/test инструменты. Это не полный SBOM и не юридическое заключение. Транзитивные Go-модули Lyrebird, Rust crates Arti, зависимости внутри libXray AAR и полный runtime dependency graph Android ещё не выгружены машинно. До первого подписанного тестового prerelease реестр нужно дополнить результатами native SBOM и human license review. Device acceptance/packet capture для этого prerelease отложены; они останутся обязательными перед стабильным публичным выпуском.

Ветка `release/native-sbom-license-pipeline` добавляет отдельный trusted workflow для генерации native/transitive CycloneDX: Arti через cargo-cyclonedx с точным Android target/features, Lyrebird через cyclonedx-gomod с Android/arm64 build constraints и embedded Go build metadata из libXray AAR. `licenses/SBOM/native-direct-components.cdx.json` остаётся только ручным direct inventory и не является полным SBOM. Генератор формирует review queue со статусом `pending-human-review`; он не утверждает лицензии и не создаёт release approval.

## 1. Встроенные runtime-компоненты

| Компонент | Закреплённая версия / артефакт | Роль в DROP//OFF | Лицензия upstream | Что важно при распространении |
|---|---|---|---|---|
| **libXray** | v26.11.9; upstream commit `5a0f7d8d1c28b34afb5727b04b26a10f6dbac7e3`; Android AAR; SHA-256 `4ddb0608ffee6e642ab9cda056c37df0b420a6b1e2be7292de33a1a3f3ca7a9a` | JNI/Go wrapper и Android API для Xray | MIT | Сохранять copyright и текст MIT. AAR зафиксирован по версии и SHA-256. |
| **Xray-core** | v26.11.9; upstream commit `676eaf66f8f05d4d558ee7a74b4736623d3feeb9`; подтягивается libXray | Прокси-движок, реализующий VLESS/Hysteria2 и маршрутизацию | MPL-2.0 | MPL относится к исходному коду Xray-core и его модификациям. При распространении исполняемой формы должны быть выполнены условия MPL, включая доступность соответствующего исходного кода под MPL и сохранение уведомлений. Не переобозначать Xray-core как Apache-2.0 или MIT. |
| **Arti** | 2.9.0; собирается из crates.io через `cargo install --locked`; Android ARM64 PIE в `libarti.so` | Tor runtime, запускаемый как отдельный процесс | Apache-2.0 **OR** MIT | Upstream предлагает выбор одной из двух лицензий. Для реестра проекта фиксируем Apache-2.0 как выбранную ветвь лицензирования Arti; сохранить upstream copyright/license notices и лицензии crates. |

**Arti feature-level license risk:** верхнеуровневая лицензия crate Arti не доказывает, что все включённые crates имеют ту же лицензию. В upstream ecosystem существуют optional crates `equix`/`hashx` с LGPL-3.0-only metadata. Пока фактический `cargo metadata` graph для Arti 2.9.0 и используемых features не проверен, нельзя исключить LGPL-covered code из бинарника. Release approval должен подтвердить отсутствие этих crates в resolved graph либо добавить соответствующие LGPL texts/source and compliance path. См. [Arti upstream repository](https://gitlab.torproject.org/tpo/core/arti), [equix package metadata](https://docs.rs/crate/equix/latest), [Arti crate feature docs](https://docs.rs/arti/2.9.0/arti/).

**Lyrebird module license note:** pkg.go.dev reports both BSD-2-Clause and BSD-3-Clause terms in the module tree. Its license page attributes the BSD-2-Clause block to The Tor Project and the BSD-3-Clause block to The Go Authors. Preserve both notices from the pinned source commit `0332f937b7406783ce894a9e2d300333a82b4790` and inventory all Go modules; do not reduce the whole binary to a single BSD license entry without this review. See [pkg.go.dev module metadata](https://pkg.go.dev/gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird).
| **Lyrebird** | 0.10.1; официальный GitLab tag; pinned commit `0332f937b7406783ce894a9e2d300333a82b4790`; Android ARM64 PIE в `liblyrebird.so` | Tor pluggable transports: obfs4, Snowflake, WebTunnel | BSD-2-Clause и BSD-3-Clause notices присутствуют в module tree | pkg.go.dev показывает отдельный BSD-2-Clause copyright block Tor Project и BSD-3-Clause block Go Authors. Оба блока сохраняются из pinned upstream source tree; resolved Go module inventory обязателен. |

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
| Go toolchain | 1.27.3; архив проверяется SHA-256 в build script | Сборка Lyrebird | Go распространяется под BSD-style license; build-time |
| Rust toolchain / Cargo | Используются при пересборке Arti; точный rustc pin задаётся окружением runner, не закреплён в проекте как версия | Сборка Arti | Rust toolchain dual MIT/Apache-2.0; build-time |
| Android NDK | NDK 28+; точная версия определяется установленным runner/SDK | Native cross-compilation | Состав NDK/LLVM и его notices требуется учитывать в build environment; NDK не включается в APK |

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

## 5. Обязательные действия до подписанного тестового APK

**Текущий статус: BLOCKED.** Ветка содержит только первичную direct inventory и tooling для SBOM. Полный native dependency graph и upstream license texts ещё не собраны. Особенно важно проверить optional LGPL-3.0-only crates Arti (`equix`/`hashx`) на фактическое присутствие в собранном runtime.

Корневая лицензия Apache-2.0 уже добавлена. Это не означает, что binary redistribution readiness достигнута: полный транзитивный inventory, MPL source delivery и пользовательский экран/пакет third-party notices остаются обязательными до публичной раздачи APK.

- [x] Зафиксировать upstream tag commits libXray v26.11.9 и Xray-core v26.11.9; при следующем обновлении сверить их с release build metadata.
- [x] Добавлен CycloneDX Gradle plugin 3.6.1; tag workflow генерирует aggregate Gradle SBOM с прямыми и транзитивными зависимостями.
- [x] Создан direct-component CycloneDX inventory для libXray/Xray-core/Arti/Lyrebird.
- [ ] Сформировать полный native/transitive SPDX или CycloneDX SBOM для runtime APK и source build.
- [ ] Выгрузить полный Gradle runtime/test dependency graph и license metadata.
- [x] Реализован Arti collector: `cargo metadata --locked`, CycloneDX для `aarch64-linux-android` и license-text inventory по точному набору features `tokio,rustls-ring,harden,bridge-client,pt-client,static-sqlite`. Сам SBOM ещё требуется сгенерировать и пройти human review.
- [x] Для Lyrebird 0.10.1 закреплён immutable commit `0332f937b7406783ce894a9e2d300333a82b4790`; build script и native SBOM collector сверяют с ним upstream tag.
- [x] Реализована проверка libXray AAR: SHA-256 pin, только shipped `arm64-v8a` payloads в runtime graph, Go build metadata/version/target validation и отдельный inventory остальных ABI. Фактический результат требует запуска pipeline.
- [x] Добавлен `collectReleaseRuntimeLicenseTexts`: извлекает LICENSE/NOTICE/COPYING/UNLICENSE/COPYRIGHT/AL2.0/LGPL2.1/DEPENDENCIES из всех resolved Release runtime JAR/AAR, сохраняет per-artifact hashes и включает тексты в in-app assets. APK verifier сверяет каждый скопированный файл с inventory. Фактический inventory ещё нужно сгенерировать и проверить.
- [x] Добавлен экран приложения «Открытые лицензии»; Gradle копирует LICENSE/NOTICE texts в APK assets, Release integrity task проверяет обязательные assets.
- [ ] Дополнить экран полными версиями, copyright и upstream-ссылками для всех shipped компонентов после завершения native dependency inventory.
- [ ] Сформировать release notices bundle и проверить, что он содержит обязательные тексты лицензий всех shipped компонентов.
- [x] Native Rust/Go и Gradle runtime license/NOTICE texts собираются в отдельный inventory и notices bundle; release gate сверяет файлы и SHA-256. Компоненты без встроенного license file явно отражаются в Gradle inventory и требуют human review.
- [x] Добавлен корневой `LICENSE` Apache-2.0 для first-party code; границы лицензии описаны в README.
- [ ] Подтвердить корректность указания правообладателя и copyright notices для всех first-party файлов; не приписывать проекту права на сторонний код.
- [x] Release gate проверяет Gradle/native SBOM, точное соответствие review queue компонентам, наличие upstream license texts, их SHA-256, first-party license и digest-bound human approval. Неизвестные/неодобренные компоненты блокируют релиз.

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
