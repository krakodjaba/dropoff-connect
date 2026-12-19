# Известные сторонние компоненты и уведомления

Дата обновления: 19 декабря 2026 года.

**Статус документа: информационный, неполный перечень. Полный аудит лицензий и полный SBOM не выполнялись.**

Этот документ фиксирует известные runtime-компоненты, версии и upstream license declarations на основании исходников проекта, build-файлов и известных upstream metadata. Он не подтверждает полноту транзитивного графа, не является юридическим заключением и не должен описываться как завершённый аудит лицензий.

В release-контуре отключены автоматическая генерация/проверка SBOM, автоматическая инвентаризация транзитивных лицензий и связанные с ними блокирующие gates. CI проверяет сборку, тесты и целостность включённых native-бинарников. Release сохраняет LICENSE/NOTICE, известные upstream license texts и pinned Xray-core source archive. Наличие этих материалов не означает, что каждая транзитивная зависимость была проверена.

Версии, dependency declarations, lock-файлы, source pins и исходники остаются в репозитории для самостоятельного исследования. Отдельный workflow native dependency analysis оставлен только как ручной необязательный исследовательский инструмент; его результат не является release gate или подтверждением полного аудита.

## 1. Встроенные runtime-компоненты

| Компонент | Закреплённая версия / артефакт | Роль в DROP//OFF | Лицензия upstream | Что важно при распространении |
|---|---|---|---|---|
| **libXray** | v26.11.9; upstream commit `5a0f7d8d1c28b34afb5727b04b26a10f6dbac7e3`; Android AAR; SHA-256 `4ddb0608ffee6e642ab9cda056c37df0b420a6b1e2be7292de33a1a3f3ca7a9a` | JNI/Go wrapper и Android API для Xray | MIT | Сохранять copyright и текст MIT. AAR зафиксирован по версии и SHA-256. |
| **Xray-core** | v26.11.9; upstream commit `676eaf66f8f05d4d558ee7a74b4736623d3feeb9`; подтягивается libXray | Прокси-движок, реализующий VLESS/Hysteria2 и маршрутизацию | MPL-2.0 | MPL относится к исходному коду Xray-core и его модификациям. При распространении исполняемой формы должны быть выполнены условия MPL, включая доступность соответствующего исходного кода под MPL и сохранение уведомлений. Не переобозначать Xray-core как Apache-2.0 или MIT. |
| **Arti** | 2.9.0; собирается из crates.io через `cargo install --locked`; Android ARM64 PIE в `libarti.so` | Tor runtime, запускаемый как отдельный процесс | Apache-2.0 **OR** MIT | Upstream предлагает выбор одной из двух лицензий. Для реестра проекта фиксируем Apache-2.0 как выбранную ветвь лицензирования Arti; сохранить upstream copyright/license notices и лицензии crates. |
| **Lyrebird** | 0.10.1; официальный GitLab tag; pinned commit `0332f937b7406783ce894a9e2d300333a82b4790`; Android ARM64 PIE в `liblyrebird.so` | Tor pluggable transports: obfs4, Snowflake, WebTunnel | BSD-2-Clause и BSD-3-Clause notices присутствуют в module tree | Сохранить оба copyright-блока: Tor Project (BSD-2-Clause) и Go Authors (BSD-3-Clause); inventory должен содержать main module и все resolved Go modules. |

**Arti feature-level license risk:** верхнеуровневая лицензия crate Arti не доказывает, что все включённые crates имеют ту же лицензию. В upstream ecosystem существуют optional crates `equix`/`hashx` с LGPL-3.0-only metadata. Release reviewer обязан проверить фактический `cargo metadata` graph, feature resolution и generated CycloneDX для Arti 2.9.0. Если LGPL-covered crates присутствуют в shipped graph, их лицензии, исходный код и соответствующий compliance path должны быть включены; отсутствие этих crates нельзя предполагать по одной верхнеуровневой лицензии. См. [Arti upstream repository](https://gitlab.torproject.org/tpo/core/arti), [equix package metadata](https://docs.rs/crate/equix/latest), [Arti crate feature docs](https://docs.rs/arti/2.9.0/arti/).

**Lyrebird module license evidence:** pkg.go.dev reports both BSD-2-Clause and BSD-3-Clause terms in the module tree. Its license page attributes the BSD-2-Clause block to The Tor Project and the BSD-3-Clause block to The Go Authors. Preserve both notices from the pinned source commit and review the exact source files. See [pkg.go.dev module metadata](https://pkg.go.dev/gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird).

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

## 5. Материалы поставки и ограничения

- Корневой `LICENSE` относится только к собственным файлам DROP//OFF.
- `licenses/THIRD_PARTY_NOTICES.md` и отдельные upstream license texts сохраняются в репозитории и включаются в release materials.
- Xray-core используется через libXray; release packaging прикладывает исходный архив Xray-core по commit из `licenses/xray-core-source.commit` и SHA-256 checksum. Это отдельная поставка исходников для выполнения применимых MPL-2.0 условий.
- Версии прямых зависимостей остаются в `app/build.gradle.kts`; версии/контент native dependencies фиксируются доступными lock-файлами, source commits и hash pins.
- В Android APK остаётся экран «Открытые лицензии» и статические LICENSE/NOTICE assets, включённые из репозитория.

Автоматическая генерация SBOM и транзитивных license inventories отключена в стандартном CI и production release workflow. Проверка таких inventories и digest-bound human approval больше не являются условиями сборки или публикации.

**Ограничение:** полный транзитивный состав зависимостей и применимость каждой лицензии не были независимо проверены. Этот документ и release assets не заявляют о завершённом аудите. Получателям следует изучать исходники, версии зависимостей и upstream notices для своей модели использования и распространения.

Ручной workflow `native-sbom.yml` и collector scripts могут использоваться отдельно для будущего исследования, но не связаны с публикацией Release и не должны трактоваться как approval.

Device acceptance, packet capture и privacy/operational validation — отдельные инженерные проверки. Удаление SBOM/license inventory gates не означает, что эти проверки выполнены.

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
