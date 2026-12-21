# DROP//OFF Connect

**Android-клиент для построения локальных VPN-маршрутов на базе Xray и Tor.**

DROP//OFF Connect объединяет Xray/libXray, Tor/Arti и управляемые pluggable transports в одном Android-приложении. Проект позволяет импортировать прокси-узлы и подписки, выбирать сетевую топологию, проверять узлы через Observatory и управлять маршрутизацией трафика непосредственно на устройстве.

[![Android CI](https://github.com/krakodjaba/dropoff-connect/actions/workflows/android-ci.yml/badge.svg?branch=main)](https://github.com/krakodjaba/dropoff-connect/actions/workflows/android-ci.yml)
[![Лицензия Apache 2.0](https://img.shields.io/badge/first--party%20code-Apache--2.0-blue.svg)](LICENSE)

> [!WARNING]
> **Статус: предварительный релиз (pre-release), не стабильная версия.** Последний опубликованный релиз — [0.4.0-p4.3.3-multi-abi](https://github.com/krakodjaba/dropoff-connect/releases/tag/v0.4.0-p4.3.3-multi-abi). Сборка, упаковка native-компонентов и проверка подписи автоматизированы. Физические runtime-испытания выполнены только для `arm64-v8a`. Остальные ABI и Universal APK прошли CI-проверки сборки и упаковки, но ещё не прошли независимые runtime-испытания на соответствующих устройствах или эмуляторах. Проверка реального сетевого трафика на внешнем шлюзе (gateway packet capture) ещё не завершена. Проект не проходил независимый аудит безопасности и не заявляет доказанное отсутствие утечек.

## Возможности

- Импорт узлов VLESS и Hysteria2, отдельных share-ссылок и HTTPS-подписок.
- Раздельное хранение групп подписок и локального профиля с вручную добавленными узлами.
- Запуск Xray через встроенный Android AAR libXray.
- Запуск Tor через Arti.
- Поддержка управляемых Tor pluggable transports через Lyrebird: Vanilla Bridge, obfs4, Snowflake и WebTunnel.
- Три конфигурируемые топологии маршрутизации: **Tor Direct**, **Proxy → Tor** и **Tor → Proxy**.
- Observatory для предварительной проверки доступности и выбора узлов.
- Индивидуальные параметры Fingerprint, Fragment и Mux для узлов.
- Настройки DNS, маршрутизация по приложениям, правила маршрутизации и защита от трекеров.
- Локальная диагностика и экспорт журналов.
- Защищённое хранение локальных секретов с AES-GCM и Android Keystore.
- Отключённые Android Backup и cleartext traffic.

## Схемы маршрутизации

| Режим | Предполагаемый маршрут |
|---|---|
| **Tor Direct** | Приложение Android → TUN → Xray routing → Arti / Tor → назначение |
| **Proxy → Tor** | Приложение Android → TUN → Xray / proxy → Arti / Tor → назначение |
| **Tor → Proxy** | Приложение Android → TUN → Xray → Arti / Tor → proxy endpoint → назначение |
| **Proxy без Tor** | Приложение Android → TUN → Xray → выбранный proxy endpoint |

Это поддерживаемые конфигурации маршрутизации, а не утверждение, что каждый режим и транспорт прошёл полный тест на физическом устройстве. Фактический сетевой маршрут и поведение при отказах должны проверяться отдельно. Подробнее: [модель безопасности и ограничения](docs/SECURITY_MODEL.md) и [план fail-closed и packet-capture испытаний](docs/FAIL_CLOSED_TEST_PLAN.md).

## Текущая версия

| Параметр | Значение |
|---|---|
| Android application ID | `digital.dropoff.mobile` |
| Версия | `0.4.0-p4.3.3-multi-abi` |
| versionCode | `23` |
| Канал | Предварительный релиз (pre-release) |
| minSdk / targetSdk | API 28 / API 36 |
| compileSdk | Android API 37.1 |
| ABI | `arm64-v8a`, `armeabi-v7a`, `x86`, `x86_64` |
| APK | Четыре ABI-specific APK и один Universal APK |
| Android Gradle Plugin | `9.5.3` |
| Kotlin Compose plugin | `2.5.0` |
| Gradle Wrapper | `9.9.4` |
| JDK для CI/release | `21` |
| libXray / Xray-core | `v26.11.9` |
| Arti | `2.9.0` |
| Lyrebird | `0.10.1` |

### Скачать

[**Открыть страницу последнего релиза и загрузить APK**](https://github.com/krakodjaba/dropoff-connect/releases/tag/v0.4.0-p4.3.3-multi-abi)

В релизе опубликованы отдельные APK для поддерживаемых ABI и Universal APK, SHA-256-файлы, build manifest и материалы по лицензиям сторонних компонентов. Выбирайте ABI, соответствующий устройству; Universal APK предназначен для устройств с одной из поддерживаемых архитектур.

Перед установкой проверяйте SHA-256 загруженного файла по checksum-файлу из того же релиза. Не устанавливайте APK из сторонних зеркал, если его происхождение и контрольная сумма не подтверждены.

## Сборка из исходников

### Требования

- Windows 10/11 x64;
- JDK 21;
- Android SDK и Android SDK Platform API 37.1;
- Android SDK Platform Tools;
- доступ к интернету для загрузки Gradle и зависимостей при первой сборке.

Для обычной сборки используются закреплённые в репозитории native payload и libXray AAR. NDK, Rust и Go не требуются для стандартной упаковки этих готовых компонентов; они нужны при самостоятельной пересборке соответствующих native-компонентов.

### Debug-сборка в Windows PowerShell

Запустить полный локальный сценарий сборки и проверок:

```powershell
.\scripts\build-ui.ps1
```

Отдельные задачи Gradle:

```powershell
.\gradlew.bat :app:testDebugUnitTest --rerun-tasks --console=plain
.\gradlew.bat :app:assembleDebug --console=plain
.\gradlew.bat :app:verifyDebugApkNativeIntegrity --console=plain
```

Результат стандартной Debug-сборки:

```text
app\build\outputs\apk\debug\app-debug.apk
```

Debug APK предназначен для разработки и тестирования. Это не production-релиз, и он не подписан production signing identity.

### Подпись production-релиза

Сборка Release требует настроенного keystore и всех переменных окружения:

- `DROP_OFF_KEYSTORE`
- `DROP_OFF_KEYSTORE_PASSWORD`
- `DROP_OFF_KEY_ALIAS`
- `DROP_OFF_KEY_PASSWORD`

Без них Release packaging завершается ошибкой. Keystore, пароли и приватные ключи нельзя добавлять в Git или публиковать в CI artifacts.

## CI и проверка релизов

В проекте настроены автоматические проверки для Pull Request, основной ветки и защищённых version tags. CI выполняет unit-тесты, сборку Android-приложения, проверку целостности native payload и содержимого APK, а release workflow дополнительно проверяет production-подпись и fingerprint сертификата.

Для multi-ABI релиза проверяются:

- наличие native-библиотек Arti и Lyrebird для каждого ABI;
- соответствие архитектуры ELF и Android ABI;
- PIE и выравнивание сегментов PT_LOAD под требования 16 KiB;
- состав каждого ABI-specific APK и Universal APK;
- SHA-256 native payload внутри APK;
- production-подпись и закреплённый fingerprint сертификата.

CI-проверки подтверждают корректность автоматизированной сборки и упаковки в пределах выполняемых тестов. Они не заменяют испытания на физических устройствах, проверку отказов сети и packet capture на внешнем шлюзе.

## Документация

- [Архитектура приложения](ARCHITECTURE.md)
- [Модель безопасности и известные ограничения](docs/SECURITY_MODEL.md)
- [План fail-closed и packet-capture испытаний](docs/FAIL_CLOSED_TEST_PLAN.md)
- [Журналирование и диагностика](docs/LOGGING.md)
- [Чек-лист публикации](docs/PUBLICATION_CHECKLIST.md)
- [Сторонние компоненты и лицензии](docs/THIRD_PARTY_NOTICES.md)
- [История изменений](CHANGELOG.md)
- [Участие в разработке](CONTRIBUTING.md)
- [Сообщение об уязвимостях](SECURITY.md)
- [Поддержать проект](SUPPORT.md)

## Безопасность и ограничения

DROP//OFF Connect использует Android VpnService и не пытается обходить системную модель VPN Android.

Приложение **не заявляет**, что оно:

- скрывает системный VPN-индикатор или уведомление Android;
- создаёт произвольные Linux network namespaces;
- изолирует приложения через отдельные kernel UID;
- гарантирует отсутствие сетевых утечек только на основании состояния VPN CONNECTED;
- прошло независимый аудит безопасности.

AES-GCM и Android Keystore защищают локальные секреты в пределах модели безопасности Android, но не дают защиты от компрометации ОС, root-доступа или runtime instrumentation. Экспортированные диагностические данные перед публикацией необходимо проверять и очищать от чувствительной информации.

Подробное описание границ безопасности и известных ограничений находится в [SECURITY_MODEL.md](docs/SECURITY_MODEL.md). О найденных уязвимостях сообщайте способом, указанным в [SECURITY.md](SECURITY.md). Не публикуйте в Issues реальные URL подписок, credentials, приватные ключи и неотредактированные диагностические архивы.

## Участие в проекте

1. Проверьте существующие Issues и Pull Requests.
2. Перед крупными архитектурными изменениями откройте Issue.
3. Создайте отдельную ветку от `main`.
4. Добавьте или обновите тесты и выполните соответствующие Gradle-проверки.
5. Откройте Pull Request с описанием изменений, результатами проверок и известными ограничениями.

Подробности — в [CONTRIBUTING.md](CONTRIBUTING.md).

## Поддержка проекта

DROP//OFF Connect разрабатывается независимо. Поддержка помогает финансировать сопровождение, тестирование на устройствах, документацию и дальнейшую разработку.

**Bitcoin (BTC): адрес для пожертвований будет опубликован отдельно после создания и проверки self-custody кошелька.** Не отправляйте средства на адреса из неофициальных сообщений или сторонних страниц. Условия и другие способы поддержки описаны в [SUPPORT.md](SUPPORT.md).

Пожертвования добровольны и не являются оплатой технической поддержки, приоритетной обработки запросов или гарантированного доступа к сборкам.

## Лицензия

Файлы проекта, права на которые принадлежат правообладателям DROP//OFF, распространяются по Apache License 2.0 — см. [LICENSE](LICENSE). Сторонние компоненты сохраняют собственные лицензии.

В частности, **Xray-core распространяется по MPL-2.0**. Лицензия MIT обёртки libXray не заменяет лицензию самого Xray-core.

Известные версии и уведомления перечислены в [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md). Этот перечень носит информационный характер и не является полным SBOM, исчерпывающей инвентаризацией транзитивных лицензий или юридическим аудитом.
