# DROP//OFF Connect

**Частная сетевая инфраструктура на Android.** DROP//OFF Connect — Android VPN-клиент на базе Xray/libXray и Tor/Arti. Проект ориентирован на управляемые сетевые топологии, независимые профили подключений, локальную диагностику и минимизацию постоянного хранения чувствительных данных.

[![Android CI](https://github.com/krakodjaba/dropoff-connect/actions/workflows/android-ci.yml/badge.svg?branch=main)](https://github.com/krakodjaba/dropoff-connect/actions/workflows/android-ci.yml)

> **Статус проекта:** активная разработка. Текущая исходная база — кандидат P4.3.0 Runtime Recovery. CI основной ветки и PR-валидация release tooling проходят успешно. Production-подписанный APK ещё не опубликован. Приёмочные испытания на физических устройствах, проверка всех сетевых топологий и packet capture на шлюзе остаются незавершёнными. Успешная сборка не доказывает отсутствие сетевых утечек.

## Возможности

- Импорт VLESS и Hysteria2, HTTPS-подписок и отдельных share-ссылок.
- Независимые группы подписок и отдельный локальный профиль для вручную импортированных ссылок.
- Xray через встроенный Android AAR libXray.
- Tor через Arti и управляемые транспорты Lyrebird: Vanilla Bridge, obfs4, Snowflake и WebTunnel.
- Три топологии: Tor Direct, Proxy → Tor и Tor → Proxy.
- Observatory: предварительная проверка узлов, выбор узла и настройка параметров соединения.
- Fingerprint, Fragment и Mux на уровне отдельного узла.
- DNS, per-app routing, настройки защиты от трекеров, диагностика и экспорт журналов.
- Локальное хранение секретов через AES-GCM и Android Keystore; Android backup и cleartext traffic отключены.

## Текущая версия исходников

| Параметр | Значение |
|---|---|
| Android application ID | **digital.dropoff.mobile** |
| Версия-кандидат | **0.4.0-p4.3.0-runtime-recovery** |
| versionCode | **20** |
| minSdk / targetSdk | API 28 / API 36 |
| compileSdk | Android API 37.1 |
| ABI | **arm64-v8a** |
| Android Gradle Plugin | **9.5.3** |
| Kotlin Compose plugin | **2.5.0** |
| Gradle Wrapper | **9.9.4** |
| JDK для CI/release | **21** |
| libXray / Xray-core | **v26.11.9** |
| Arti | **2.9.0** |
| Lyrebird | **0.10.1** |

Это версия-кандидат, а не стабильный публичный релиз. Тег релиза должен в точности совпадать с Gradle versionName: префикс v плюс значение versionName.

## Локальная сборка (Windows 10/11)

Требования:

- Windows 10/11 x64;
- JDK 21;
- Android SDK с Platform API 37.1 и Platform Tools;
- интернет для загрузки Gradle и зависимостей при первой сборке или пустом кэше.

ARM64-бинарники Arti и Lyrebird, а также AAR libXray закреплены контрольными суммами и проверяются во время Gradle build. NDK, Rust и Go не нужны для обычной упаковки, если используются проверенные бинарники из репозитория. Эти toolchain нужны при намеренной пересборке native-компонентов.

Полная локальная Debug-сборка и проверки:

    .\scripts\build-ui.ps1

Отдельные Gradle-задачи:

    .\gradlew.bat :app:testDebugUnitTest --rerun-tasks --console=plain
    .\gradlew.bat :app:assembleDebug --console=plain
    .\gradlew.bat :app:verifyDebugApkNativeIntegrity --console=plain

Результат: app\build\outputs\apk\debug\app-debug.apk. Debug APK предназначен для разработки и тестирования, не является production-релизом и не использует production signing identity.

## CI и публикация релизов

| Событие | Workflow | Runner | Результат |
|---|---|---|---|
| PR в main | .github/workflows/release-pr-validation.yml | GitHub-hosted Ubuntu | Проверка синтаксиса PowerShell и сборка Debug APK |
| Push в main | .github/workflows/android-ci.yml | Выделенный self-hosted Windows x64 | JDK/SDK, PowerShell, unit tests, Debug APK, native integrity, CI artifact |
| Push защищённого тега v* | .github/workflows/android-release.yml | Self-hosted Windows x64 + environment production | Подписанный Release APK, проверка подписи и GitHub Release |

### Запуск production release

Релиз запускается push-ем version tag, который в точности соответствует Gradle versionName. Для текущего кандидата это:

    v0.4.0-p4.3.0-runtime-recovery

Не создавай этот тег просто для проверки CI. Тег выпускается только после device acceptance и выполнения publication checklist.

Release workflow отклоняет тег, если:
1. Формат или значение тега не совпадает с Gradle versionName.
2. Тег указывает не на точный текущий commit ветки main.
3. GitHub не считает тег защищённым активным ruleset для v*.
4. Signing secrets недоступны в GitHub environment production.
5. Не проходят Release build, native integrity, APK signature или проверка закреплённого fingerprint сертификата.

Workflow публикует production-подписанный APK, SHA-256, build manifest, архив исходников, notices и архив исходников Xray-core по закреплённому commit. Debug APK в production Release не публикуется.

Подробности: [сборка, подпись и выпуск](docs/RELEASE_ENGINEERING.md). Не коммить keystore, private key, пароли подписи или локальные signing properties.

## Архитектура и безопасность

- [Архитектура приложения](ARCHITECTURE.md)
- [Модель безопасности и ограничения](docs/SECURITY_MODEL.md)
- [План fail-closed и packet-capture тестов](docs/FAIL_CLOSED_TEST_PLAN.md)
- [Журналы и диагностика](docs/LOGGING.md)
- [Сборка и выпуск](docs/RELEASE_ENGINEERING.md)
- [Текущий статус сборки](docs/BUILD_STATUS.md)
- [Чек-лист публикации](docs/PUBLICATION_CHECKLIST.md)
- [Известные сторонние компоненты и notices](docs/THIRD_PARTY_NOTICES.md)

DROP//OFF не заявляет, что обычное Android-приложение может скрыть системный VPN-интерфейс от других приложений, создавать произвольные network namespaces, изолировать процессы отдельными kernel UID или гарантировать отсутствие утечек без тестирования на физическом устройстве. Статус VPN CONNECTED, unit tests и успешная сборка APK не заменяют packet capture на внешнем шлюзе.

## Участие в разработке и сообщения об уязвимостях

1. Перед крупными архитектурными изменениями открой Issue.
2. Создай отдельную ветку от main.
3. Добавь или обнови тесты.
4. Запусти локальную сборку или релевантные Gradle-проверки.
5. Открой PR с описанием изменений, тестовых результатов и известных ограничений.

См. [CONTRIBUTING.md](CONTRIBUTING.md). Об уязвимостях сообщай по правилам [SECURITY.md](SECURITY.md). Не публикуй в открытых Issue реальные subscription URL, credentials, private keys или неотредактированные диагностические архивы.

## Лицензия

Собственные файлы DROP//OFF, права на которые принадлежат проекту, распространяются по Apache License 2.0 — см. [LICENSE](LICENSE). Сторонние компоненты сохраняют собственные лицензии. В частности, Xray-core остаётся под MPL-2.0; MIT для wrapper libXray не отменяет лицензию Xray-core.

Известные версии и notices перечислены в [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md). Это информационный неполный перечень, а не полный SBOM, исчерпывающий транзитивный license inventory или юридический аудит.

В репозитории сохраняются известные LICENSE/NOTICE, декларации зависимостей, source pins и материалы поставки исходников Xray-core. Автоматическая генерация SBOM и транзитивные license-inventory gates намеренно удалены из CI/release. Полный аудит лицензий не заявляется.
