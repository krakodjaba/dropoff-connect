# DROP//OFF Connect — архитектура

**Базовая версия:** кандидат P4.3.0 Runtime Recovery, versionCode 20, Android application ID digital.dropoff.mobile. Документ описывает текущую архитектуру исходников и CI/release. Он не является подтверждением работоспособности всех режимов на физических устройствах.

## 1. Назначение и границы платформы

DROP//OFF Connect — Android VPN-клиент, объединяющий:

- Android VpnService как единственного владельца TUN-интерфейса;
- Xray через встроенный Android AAR libXray;
- Tor через исполняемый ARM64 runtime Arti;
- Lyrebird как управляемый helper для pluggable transports;
- UI на Jetpack Compose и управление состоянием через ViewModel.

Xray, Arti и Lyrebird не являются отдельными Android VPN-приложениями. Приложение не создаёт произвольные Linux network namespaces и отдельные kernel network identities. Системный VPN-индикатор и уведомление Android остаются видимыми платформе.

## 2. Компонентная схема

    Compose UI
      └─ MainActivity / DropOffApp
           └─ MainViewModel
                ├─ SecureStore (AES-GCM / Android Keystore)
                ├─ SubscriptionParser / SubscriptionHttpClient
                ├─ Observatory / выбор узла
                ├─ routing и Tor policies
                └─ DropOffVpnService
                     ├─ Android VpnService + TUN
                     ├─ Xray через libXray AAR (native runtime в процессе приложения)
                     └─ Arti 2.9.0 (ARM64 child executable)
                          └─ Lyrebird 0.10.1 (managed PT helper)

| Область | Ответственность |
|---|---|
| MainActivity, ui/DropOffApp.kt | Compose UI, навигация и действия пользователя |
| ui/MainViewModel.kt | Профили, выбранный узел, настройки, Observatory и команды подключения |
| vpn/DropOffVpnService.kt | Foreground VPN service, TUN lifecycle и runtime orchestration |
| vpn/RuntimeStopCoordinator.kt | Координация ограниченной остановки Xray/Arti |
| core/LibXrayBridge.kt, core/XrayConfigFactory.kt | Интеграция libXray и генерация Xray-конфигурации |
| tor/ArtiRuntime.kt | Lifecycle Arti, SOCKS endpoint и transports |
| data/SecureStore.kt | Локальное хранение секретов |
| data/SubscriptionParser.kt, SubscriptionHttpClient.kt | Импорт и обновление узлов/подписок |
| diagnostics/ObservatoryProbeEngine.kt | Preflight probes и измерения узлов |
| diagnostics/RuntimeLogStore.kt | Ограниченный локальный журнал |

## 3. Данные и модель профилей

Приложение поддерживает отдельные share-ссылки и HTTPS subscription URL.

- Вручную импортированные share-ссылки хранятся в выделенном локальном профиле.
- Каждая HTTPS-подписка имеет собственную группу: URL, metadata, узлы, время обновления и исключённые узлы.
- Импорт транзакционный: сначала parse и validation, затем обновление только целевой группы.
- Ошибка HTTP или parse не должна удалять ранее сохранённые узлы подписки.
- Повторный импорт share-ссылок объединяет узлы, удаляет точные дубликаты и разрешает конфликты тегов, не затрагивая другие группы.
- Добавление новой подписки не должно незаметно переключать активный профиль.

Чувствительные credentials узлов и subscription URL хранятся через AES-GCM с ключом Android Keystore. Android backup и cleartext traffic отключены в конфигурации приложения. Это снижает риск раскрытия данных в обычном хранилище и backup, но не защищает от root, компрометации ОС или runtime instrumentation.

## 4. VPN и proxy runtime

### Последовательность подключения

1. ViewModel проверяет выбранный профиль/узел и исключает конфликтующие runtime-операции.
2. Observatory выполняет preflight и при необходимости выбирает узел.
3. Формируется Xray-конфигурация: routing, DNS, outbounds и topology-specific dialer relationships.
4. Android запускает foreground DropOffVpnService.
5. Service создаёт TUN и запускает Xray через libXray.
6. Для Tor-режимов запускается Arti и при необходимости Lyrebird.
7. После выполнения требуемых условий запускается health monitoring и UI получает runtime state.

Порядок запуска зависит от топологии и зависимостей underlay.

### Сетевые топологии

| Режим | Предполагаемый маршрут |
|---|---|
| VLESS / Hysteria2 без Tor | App traffic → TUN → Xray → настроенный proxy endpoint |
| Tor Direct | App traffic → TUN → Xray routing → Arti → Tor network |
| Proxy → Tor | App traffic → TUN → Xray proxy/chain → Arti SOCKS underlay → Tor network |
| Tor → Proxy | App traffic → TUN → Xray outbound с dialer через Arti SOCKS → Tor network → proxy endpoint |

Поддерживаемые Tor transport modes: прямое соединение, Vanilla Bridge, obfs4, Snowflake и WebTunnel. Lyrebird обслуживает соответствующий managed pluggable transport process.

Это целевые схемы маршрутизации, а не доказательство корректного packet flow. Каждый режим требует device-level testing и внешнего packet capture, прежде чем заявлять об отсутствии утечек.

### Socket protection и underlay

Собственные proxy/Tor runtime должны выходить в underlay без рекурсивной маршрутизации transport sockets обратно в TUN. Сокеты Xray защищаются через Android VpnService.protect(). Routing policy и process lifecycle должны сохранять это разделение при подключении, отключении, смене сети и аварийном восстановлении.

### Остановка и восстановление после ошибки

Обычная остановка пытается независимо остановить Xray и Arti. TUN не должен закрываться, пока обязательный runtime-компонент заведомо активен. Неудачная или неподтверждённая остановка остаётся состоянием ошибки, а не отображается как чистый disconnect.

P4.3.0 содержит bounded emergency-recovery path: Arti может быть принудительно завершён, Xray получает ограниченную по времени попытку штатной остановки, а завершение процесса приложения служит последним способом восстановления зависшего in-process native runtime. Завершение процесса закрывает его TUN descriptor; UI закрывается, приложение нужно открыть заново. Это не эквивалент системной кнопки Force stop в Android Settings.

Очистка дочерних процессов Lyrebird, startup rollback и повторное подключение после сбоя требуют приёмочных испытаний на физическом устройстве.

## 5. Routing, DNS и Observatory

- VpnService.Builder конфигурирует TUN и per-app routing.
- Режимы ALL, ONLY_SELECTED и EXCLUDE_SELECTED имеют разные правила включения приложений.
- Advanced routing rules валидируются до применения.
- Обязательный Tor hop не должен незаметно заменяться прямым выходом при отказе этого hop.
- DNS-настройки преобразуются в Xray routing/runtime configuration.
- Observatory проверяет узлы до запуска VPN, измеряет доступность/задержку и может выбрать подходящий узел.
- Observatory не должен считать частично активный или неочищенный TUN чистым disconnected state.

## 6. Native payload и целостность

Приложение собирается только для ABI arm64-v8a.

| Компонент | Версия | Упаковка |
|---|---:|---|
| libXray / Xray-core | v26.11.9 | Встроенный Android AAR |
| Arti | 2.9.0 | ARM64 Android PIE executable под именем libarti.so |
| Lyrebird | 0.10.1 | ARM64 Android PIE executable под именем liblyrebird.so |

Файлы Arti и Lyrebird закреплены SHA-256 Git blob identifiers. Gradle проверяет исходные бинарники и соответствие содержимого APK тем же pins. Дополнительно проверяются ARM64 ELF headers. AAR libXray и upstream archive закреплены SHA-256.

Это подтверждает, что checked-in и packaged файлы соответствуют заданным pins. Это не доказывает безопасность upstream source, воспроизводимость бинарников из исходников или полноту аудита транзитивных компонентов.

## 7. Механизмы безопасности и ограничения

Реализованные в исходниках механизмы: AES-GCM и Android Keystore для локальных секретов; HTTPS-only получение подписок с ограничениями redirect/response; отключённые Android backup и cleartext traffic; socket protection Xray через VpnService; временные credentials для Proxy → Tor SOCKS underlay; ограниченные локальные журналы и best-effort redaction; проверка целостности native binaries; разделение Debug CI и production signing.

Известные ограничения:

- Произвольные network namespaces и отдельные kernel UID не создаются.
- Системный VPN indicator/notification не скрывается.
- SOCKS listener Arti ограничен loopback, но другое приложение на устройстве потенциально может обнаружить или обратиться к локальному listener в зависимости от поведения Android.
- Reserve-then-release allocation порта оставляет короткое TOCTOU окно до bind.
- Guard/PIN — app-level controls, а не аппаратная аутентификация.
- Panic Wipe выполняет логическое удаление sandbox-данных и Keystore alias, а не forensic overwrite flash.
- Redaction логов best effort; экспортированные diagnostics требуют проверки.
- Настроенный Tor bridge/transport не доказывает успешный bootstrap.
- CI, unit tests и VPN CONNECTED не доказывают отсутствие утечек.

См. [SECURITY_MODEL.md](docs/SECURITY_MODEL.md) и [FAIL_CLOSED_TEST_PLAN.md](docs/FAIL_CLOSED_TEST_PLAN.md).

## 8. Архитектура сборки и CI

### PR validation

Workflow .github/workflows/release-pr-validation.yml запускается для PR в main на GitHub-hosted Ubuntu. Он проверяет синтаксис PowerShell release/build scripts и собирает Debug APK. Недоверенный PR-код не исполняется на постоянном Windows runner и не получает production signing secrets.

### CI основной ветки

Workflow .github/workflows/android-ci.yml запускается при push в main и ручном запуске на main. Используется выделенный self-hosted Windows x64 runner. Проверяются JDK 21 и Android SDK Platform API 37.1, синтаксис PowerShell scripts, Gradle unit tests, Debug APK, native source/packaged APK integrity, staging артефактов, SHA-256 и build manifest.

Workflow загружает Debug APK artifact со сроком хранения семь дней и сохраняет пять последних локальных сборок runner. Установка на физическое устройство и packet capture не выполняются.

### Production release

Workflow .github/workflows/android-release.yml запускается только при push тега v*. Tag ruleset активен и защищает refs/tags/v* от удаления, обновления и non-fast-forward изменений.

    Reviewed main commit
      ├─ PR validation
      ├─ main Android CI
      └─ protected tag v<versionName>
           └─ environment production
                ├─ проверка tag, main HEAD и Gradle version
                ├─ материализация PKCS12 keystore в RUNNER_TEMP
                ├─ unit tests и Release build
                ├─ native payload integrity в Release APK
                ├─ проверка APK signature через apksigner
                ├─ сравнение signer certificate SHA-256 pin
                ├─ checksum, manifest и source/notices assets
                └─ публикация GitHub Release

Workflow использует environment-scoped signing secrets и удаляет временный keystore в cleanup step с условием always(). Private key и пароли нельзя коммитить или загружать как artifacts. Production-signed release workflow ещё не выполнялся; первый запуск является операционной проверкой runner, environment и signing secrets.

## 9. Release signing и versioning

Gradle Release packaging fail-closed: задачи packageRelease и validateSigningRelease требуют все signing environment variables и существующий файл keystore. Debug build не требует production credentials.

Текущий кандидат имеет versionName 0.4.0-p4.3.0-runtime-recovery. Тег должен быть ровно v0.4.0-p4.3.0-runtime-recovery, если версия приложения предварительно не изменена.

Fingerprint сертификата закреплён отдельно от keystore и сравнивается с apksigner --print-certs. Замена signing identity ломает обычное обновление установленного приложения с тем же package ID. Необходимо хранить зашифрованные offline backups PKCS12 keystore и его пароля.

Подробности: [RELEASE_ENGINEERING.md](docs/RELEASE_ENGINEERING.md).

## 10. Лицензии и source delivery

Корневой Apache-2.0 относится только к first-party файлам, права на которые принадлежат проекту. Сторонние компоненты сохраняют upstream licenses. Xray-core остаётся MPL-2.0; MIT для libXray не меняет лицензию Xray-core.

Release сохраняет известные LICENSE/NOTICE и готовит source archive закреплённого Xray-core commit. Генерация SBOM, исчерпывающий транзитивный license inventory и digest-bound human approval удалены из стандартного CI/release. Полный SBOM и полный аудит лицензий не заявляются.

См. [THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md).
