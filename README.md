# DROP//OFF Mobile

**Частная сетевая инфраструктура на Android.** DROP//OFF Mobile — клиент для построения локальной VPN-маршрутизации на базе Xray/libXray и Tor/Arti. Проект ориентирован на контроль маршрута, раздельные профили подключений, прозрачную диагностику и минимизацию локально сохраняемых секретов.

 > **Статус проекта:** активная разработка, не production-релиз. P4.3.0 Runtime Recovery находится в `main`; production signing identity подготовлена, но production APK ещё не опубликован. SBOM и транзитивные license-inventory gates удалены из CI/release; полный аудит лицензий не заявляется. Device acceptance и packet-capture testing остаются отдельными незавершёнными инженерными проверками. Успешная сборка CI не доказывает отсутствие сетевых утечек.

## Возможности

- Импорт VLESS, Hysteria2 и HTTPS-подписок, включая несколько независимых профилей.
- Локальный профиль для отдельных share-ссылок; добавление узлов не должно удалять другие профили.
- Xray через libXray AAR: прокси-подключения, цепочки и расширенные правила маршрутизации.
- Tor через Arti 2.9.0; Vanilla Bridge, obfs4, Snowflake и WebTunnel через Lyrebird 0.10.1.
- Три клиентские схемы: Tor Direct, Proxy → Tor и Tor → Proxy.
- Observatory: проверка узлов, Smart Select и адаптивное восстановление параметров соединения.
- Параметры Fingerprint, Fragment и Mux на уровне отдельного узла.
- DNS-настройки, per-app routing, локальная защита от трекеров, диагностика и экспорт логов.
- AES-GCM-хранилище на Android Keystore, отключённое резервное копирование и локальные диагностические журналы.

## Текущая версия исходников

| Параметр | Значение |
|---|---|
| Версия-кандидат | **0.4.0-p4.3.0-runtime-recovery** |
| versionCode | **20** |
| applicationId | **digital.dropoff.mobile** |
| minSdk | Android 9 / API 28 |
| ABI | ARM64-v8a |
| Xray wrapper | libXray v26.11.9 |
| Tor runtime | Arti 2.9.0 |
| Pluggable transports | Lyrebird 0.10.1 |

P4.3.0 — версия-кандидат в `main`; production Release ещё не собран и не опубликован. Для текущего состояния сборки и проверок см. [статус сборки](docs/BUILD_STATUS.md).

## Сборка и установка на Windows

Требования для обычной сборки из репозитория:

- Windows 10/11 x64;
- JDK 21;
- Android SDK Platform API 37.1 и Platform Tools;
- доступ к Gradle Wrapper при первом запуске;
- подключение к интернету для загрузки Gradle/зависимостей, если они ещё не закэшированы.

В репозитории закреплены проверенные ARM64-бинарники Arti и Lyrebird и libXray AAR. Обычная сборка проверяет их контрольные суммы; NDK/Rust/Go нужны при намеренной пересборке native-компонентов, а не при стандартной упаковке.

~~~powershell
.\scripts\build-ui.ps1
~~~

Скрипт выполняет unit-тесты, собирает Debug APK, проверяет native integrity и APK-подпись. CI выполняет проверку и сборку Debug APK на настроенном Windows runner. Диагностика Android-устройств не запускается автоматически и не отправляется в CI artifacts.

Для ручного запуска отдельных этапов:

~~~powershell
.\gradlew.bat :app:testDebugUnitTest --rerun-tasks --console=plain
.\gradlew.bat :app:assembleDebug --console=plain
.\gradlew.bat :app:verifyDebugApkNativeIntegrity --console=plain
~~~

### Установка последней локальной CI-сборки

Workflow сохраняет только Debug APK, SHA-256 и минимальный build manifest. Локально остаются пять последних сборок. Скрипт установки выбирает последнюю завершённую сборку, сверяет SHA-256 и устанавливает APK поверх текущего приложения через `adb install -r`.

~~~powershell
.\scripts\install-latest-runner-apk.ps1

# При нескольких ADB-устройствах можно указать serial явно:
.\scripts\install-latest-runner-apk.ps1 -Device "SERIAL"
~~~

Скрипт не сканирует Downloads/Desktop/весь диск, не скачивает случайные ZIP и не удаляет данные приложения. Путь к каталогу можно изменить параметром -BuildRoot.

Подробности: [сборка и выпуск](docs/RELEASE_ENGINEERING.md), [Windows runner](docs/WINDOWS_SELF_HOSTED_RUNNER.md). Production tag workflow: `.github/workflows/android-release.yml`. Signing bootstrap: `scripts/setup-release-signing.ps1`.

## Архитектура и безопасность

- [Архитектура приложения](ARCHITECTURE.md)
- [Модель безопасности](docs/SECURITY_MODEL.md)
- [План fail-closed и packet-capture тестов](docs/FAIL_CLOSED_TEST_PLAN.md)
- [Работа с логами](docs/LOGGING.md)
- [Сторонние компоненты и лицензии](docs/THIRD_PARTY_NOTICES.md)

DROP//OFF не заявляет, что обычное Android-приложение может скрыть системный VPN-интерфейс от всех приложений, создавать произвольные network namespaces или гарантировать отсутствие утечек без проверки на устройстве. Статус CONNECTED, unit-тесты и успешная сборка не являются доказательством no-leak. Для этого предусмотрены отдельные сценарии с захватом трафика на физическом шлюзе.

## Участие в разработке

Контрибьюции приветствуются:

1. Перед крупной работой откройте Issue и согласуйте решение.
2. Создайте отдельную ветку от main.
3. Добавьте или обновите unit-тесты.
4. Запустите build script либо как минимум Gradle unit tests.
5. Откройте Pull Request с описанием изменений, тестов и известных ограничений.

См. [CONTRIBUTING.md](CONTRIBUTING.md). Для уязвимостей используйте [SECURITY.md](SECURITY.md), не публикуйте секреты и реальные subscription URL в открытых Issue.

## Поддержка проекта

Канал для донатов пока не подключён. Не отправляйте деньги по ссылкам из сторонних сообщений; официальный способ поддержки будет опубликован здесь после настройки и проверки владельцем проекта.

## Лицензия проекта и сторонние компоненты

**Собственные исходные файлы DROP//OFF Mobile, права на которые принадлежат правообладателям проекта и которые распространяются в составе этого репозитория, лицензированы по Apache License 2.0.** Полный текст находится в корневом файле [LICENSE](LICENSE).

Apache-2.0:
- разрешает коммерческое и некоммерческое использование, модификацию и распространение при соблюдении условий лицензии;
- содержит явное предоставление патентных прав от контрибьюторов и условие прекращения патентной лицензии при определённых патентных исках;
- не распространяется автоматически на сторонние библиотеки, бинарники, товарные знаки или материалы, права на которые принадлежат другим лицам.

**Лицензии сторонних компонентов сохраняются независимо от лицензии DROP//OFF.** Apache-2.0 не заменяет и не отменяет MPL-2.0 для Xray-core, MIT для libXray wrapper, BSD-3-Clause для Lyrebird и отдельные лицензии crates/modules.

Основные компоненты и их лицензии перечислены в [реестре сторонних компонентов](docs/THIRD_PARTY_NOTICES.md). Это информационный неполный перечень, а не юридическое заключение, полный SBOM или завершённый аудит транзитивных зависимостей. Полный состав Go-модулей Lyrebird, Rust crates Arti и AAR независимо не подтверждён.

Основные компоненты, фактически включаемые в APK:

| Компонент | Версия | Лицензия компонента |
|---|---:|---|
| libXray wrapper | v26.11.9 | MIT |
| Xray-core внутри libXray | v26.11.9 | MPL-2.0 |
| Arti | 2.9.0 | Apache-2.0 OR MIT (для поставки выбрана Apache-2.0) |
| Lyrebird | 0.10.1 | BSD-3-Clause |
| AndroidX / Jetpack Compose | версии из Gradle/BOM | Apache-2.0 |
| Kotlin / kotlinx.coroutines | 2.4.10 / 1.10.2 | Apache-2.0 |
| ZXing Core | 3.5.4 | Apache-2.0 |

Тестовые зависимости отдельно: JUnit 4.13.2 — EPL-1.0; org.json 20250517 — Public Domain. Они объявлены в testImplementation и не должны попадать в production APK.

При распространении сохраняются применимые лицензии и copyright/license notices сторонних компонентов; сторонний код не переобозначается как собственный. APK содержит экран «Открытые лицензии» и доступные в репозитории статические LICENSE/NOTICE assets. Release дополнительно прикладывает notices bundle и pinned Xray-core source archive. Полный транзитивный inventory и полный аудит лицензий не выполнялись и не заявляются.

См. [чек-лист публикации](docs/PUBLICATION_CHECKLIST.md).
