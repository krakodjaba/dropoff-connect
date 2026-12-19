# Архитектура DROP//OFF Mobile

**Актуальная базовая версия:** P4.3.0 Runtime Recovery, влита в \`main\`. CI на merge commit прошёл. Ветка \`release/public-readiness\` содержит отдельную подготовку к публикации. На дату обновления физический device acceptance и packet capture не подтверждены; production signing и публичный Release ещё не настроены.

## 1. Назначение и границы

DROP//OFF Mobile — Android VPN-клиент для локальной маршрутизации через Xray/libXray и Tor/Arti. Приложение владеет единственным Android \`VpnService\` и одним TUN-интерфейсом. Xray и Arti не являются отдельными Android VPN-приложениями.

Цели архитектуры:
- управляемые профили VLESS/Hysteria2 и HTTPS-подписок;
- независимые топологии Xray/Tor;
- явный lifecycle runtime и fail-closed cleanup;
- локальное хранение чувствительных параметров с минимизацией журналирования;
- воспроизводимая сборка и проверяемые артефакты;
- отделение CI Debug APK от подписанного production Release.

Приложение не обещает скрыть системный VPN-интерфейс от других Android-приложений, создать произвольные network namespaces, защитить скомпрометированную ОС или гарантировать отсутствие утечек без проверки на физическом устройстве и packet capture.

## 2. Компонентная схема

~~~text
Compose UI
  └─ MainViewModel
       ├─ SecureStore (AES-GCM / Android Keystore)
       ├─ SubscriptionParser + SubscriptionHttpClient
       ├─ Observatory / node selection
       └─ DropOffVpnService
            ├─ Android VpnService + TUN
            ├─ Xray / libXray AAR (in-process native runtime)
            └─ Arti 2.9.0 (child ARM64 executable)
                 └─ Lyrebird 0.10.1 (managed PT child process)
~~~

### UI и управление состоянием

- \`MainActivity\` поднимает Compose UI и обрабатывает разрешение Android VPN.
- \`DropOffApp\` содержит навигацию и экраны.
- \`MainViewModel\` владеет профилями, выбранным узлом, настройками, Observatory и командами подключения.
- \`VpnStateBus\` передаёт состояние VPN Service в UI.
- \`RuntimeLogStore\` хранит ограниченный локальный журнал приложения и runtime-события.

### Хранение данных

- \`SecureStore\` шифрует строки через AES-GCM с ключом Android Keystore.
- Подписки и узлы сериализуются в локальное хранилище; bearer URL и параметры узлов не должны попадать в обычные диагностические сообщения.
- \`SubscriptionGroup\` хранит профиль, URL удалённой подписки, metadata, узлы, время обновления и исключённые узлы.
- Отдельный профиль \`local-share-links\` предназначен для вручную импортированных share-ссылок и не является HTTP-подпиской.
- Импорт транзакционный: сначала успешный parse, затем обновление только целевой группы; ошибка парсинга не изменяет существующие данные.
- Android backup отключён через manifest. Это снижает риск копирования локальных профилей в backup, но не защищает данные от root или скомпрометированной ОС.

## 3. Импорт и модель профилей

Поддерживаются отдельные URI-конфигурации и HTTPS-подписки. Импорт share-ссылок сохраняется в локальный профиль. Повторный импорт объединяет новые узлы с существующими; точные дубликаты отбрасываются, конфликтующие теги переименовываются с синхронным обновлением Xray outbound tag.

Добавление новой HTTPS-подписки создаёт отдельную группу. Активный профиль не должен переключаться автоматически, если пользователь уже работал с другим профилем. Обновление существующей подписки заменяет содержимое только этой группы после успешного получения и разбора ответа. Ошибка загрузки или parse не должна стирать ранее сохранённые узлы.

## 4. VPN lifecycle

### Подключение

1. ViewModel проверяет наличие узлов и конфликтующих операций.
2. Observatory выполняет preflight и при необходимости выбирает узел.
3. Формируется Xray JSON с выбранными цепочками, DNS, правилами маршрутизации и per-node connection profile.
4. Android запускает foreground \`DropOffVpnService\`.
5. Service создаёт TUN, регистрирует socket protector и запускает Xray.
6. В Tor-топологиях запускается Arti и при необходимости Lyrebird.
7. После подтверждения компонентов запускается health monitor и публикуется CONNECTED.

Порядок Xray/Arti зависит от топологии. Для Proxy → Tor Xray должен предоставить Arti локальный аутентифицированный SOCKS underlay. Для Tor → Proxy Xray направляет первое прокси-соединение через Arti SOCKS.

### Обычное отключение

\`RuntimeStopCoordinator\` пытается остановить Xray и Arti независимо друг от друга. TUN закрывается только после подтверждения остановки обоих компонентов. Если хотя бы один компонент не остановлен, состояние остаётся ошибочным, а TUN удерживается для fail-closed поведения; пользователь может повторить остановку.

### Ошибка старта и повторное подключение

Если запуск не удался, но rollback успешно остановил Xray/Arti и закрыл TUN, Service публикует DISCONNECTED с диагностическим сообщением. Если очистка не подтверждена, статус остаётся ERROR и обычный preflight не должен считать runtime отключённым.

### Аварийный сброс

В P4.3.0 удержание основной кнопки подключения в течение 5 секунд инвалидирует текущую generation runtime, принудительно завершает управляемый процесс Arti, ограниченное время пытается остановить Xray и закрыть TUN, а при зависшем lifecycle lock или неподтверждённой остановке Xray завершает процесс приложения как последний уровень восстановления.

**Ограничение Android:** обычное приложение не может вызвать системный forceStopPackage() для самого себя через публичный API. Это не эквивалент кнопки Force stop в Android Settings. При аварийном завершении процесса UI закроется; приложение потребуется открыть заново. Xray встроен в процесс приложения, поэтому завершение процесса убивает его native runtime. Arti завершается отдельно перед fallback. Реальное поведение и PT helper-процессы должны быть проверены на устройстве.

## 5. Сетевые топологии

| Режим | Путь |
|---|---|
| VLESS без Tor | Приложение → TUN → Xray → пользовательский proxy endpoint |
| Tor Direct | Приложение → TUN → Xray routing policy / Arti bootstrap через underlay |
| Proxy → Tor | Приложение → TUN → Xray proxy/chain → локальный SOCKS underlay → Arti → Tor |
| Tor → Proxy | Приложение → TUN → Xray outbound, dialerProxy через Arti SOCKS → Tor → proxy endpoint |

Tor transport: Direct, Vanilla Bridge, obfs4, Snowflake и WebTunnel. Lyrebird используется как отдельный managed transport helper.

## 6. Маршрутизация и Observatory

- Xray/libXray обслуживает прокси-трафик и цепочки.
- \`VpnService.Builder\` задаёт TUN и per-app routing.
- ALL, ONLY_SELECTED и EXCLUDE_SELECTED имеют разные и явные правила включения приложений.
- Встроенные процессы DROP//OFF должны иметь возможность выходить в underlay; сокеты Xray защищаются через \`VpnService.protect()\`.
- Advanced Routing валидирует правила и не должен создавать непреднамеренный direct/node bypass в Tor-топологиях.
- Observatory выполняется до старта VPN, проверяет узлы, измеряет задержку/потери и может подобрать совместимые параметры Fingerprint/Fragment.
- Observatory не запускается при активном или неочищенном туннеле.

## 7. Границы доверия и защита

Реализованные механизмы:
- AES-GCM и Android Keystore для локальных секретов;
- HTTPS-only fetch подписок, ограничение размеров и проверка redirect;
- отключённые backup и cleartext traffic;
- session-scoped loopback endpoints и временные credentials для Proxy → Tor underlay;
- ограниченные журналы и best-effort redaction;
- проверка контрольных сумм native runtime и содержимого APK;
- разделение Debug CI и production signing.

Не заявляется:
- сокрытие системного VPN от всех Android-приложений;
- произвольные network namespaces или отдельные kernel UID;
- защита от root/скомпрометированной ОС;
- гарантированное отсутствие сетевых утечек без packet capture;
- полноценная изоляция Arti SOCKS от других приложений того же устройства;
- автоматическое OTA-обновление.

## 8. Сборка и артефакты

### Debug CI

GitHub Actions workflow \`.github/workflows/android-ci.yml\` выполняется на self-hosted Windows X64 runner TWS. Он проверяет JDK 21 и Android SDK API 37.1, синтаксис PowerShell scripts, unit tests, Debug APK и integrity Arti/Lyrebird. Debug APK и diagnostics загружаются как Actions artifacts; они не являются production-релизом.

Локальные build outputs сохраняются в \`%USERPROFILE%\\dropoff-mobile-builds\\<run>-<attempt>\`. Installer использует только этот каталог и обязан проверить SHA-256 до \`adb install -r\`.

### Production Release

Production Release собирается по защищённому version tag `v<versionName>` на self-hosted Windows runner. Поток выпуска:

~~~text
Reviewed main commit
   │
   ├─ PR CI + unit tests + Debug/native integrity
   │
   └─ protected version tag v<versionName>
          │
          └─ release workflow
               ├─ decode keystore from GitHub Secret into RUNNER_TEMP
               ├─ verify tag ↔ versionName/versionCode
               ├─ unit tests + signed assembleRelease
               ├─ native runtime integrity
               ├─ apksigner verify + certificate fingerprint pin
               ├─ SHA-256 + build manifest + source archive
               ├─ LICENSE/NOTICE bundle + pinned Xray-core source archive
               └─ create GitHub Release and upload assets
~~~

Release workflow имеет только `contents: write`; secrets доступны только job, запускаемому по tag. Fork PR не получают доступ к keystore. Ключ не хранится в Git, workspace artifacts или логах. Временный файл keystore удаляется в cleanup step.

### Signing model

DROP//OFF sideload distribution использует собственный стабильный production keystore. RSA 4096, PKCS12, срок действия не менее 25 лет; alias и пароли задаются отдельно. SHA-256 fingerprint сертификата фиксируется как GitHub Secret `DROP_OFF_SIGNING_CERT_SHA256` и сравнивается с выводом `apksigner --print-certs`.

Потеря ключа означает невозможность обновить уже установленную копию приложения поверх старой с тем же package ID. Keystore и пароль должны иметь отдельную зашифрованную offline backup-копию. Ротация допустима только через заранее спланированную миграцию/переустановку, а не незаметную замену файла.

Локальный bootstrap: `scripts/setup-release-signing.ps1`. Он генерирует ключ на машине владельца и загружает его в GitHub Actions Secrets через GitHub CLI. Сам ключ и пароли не должны передаваться в чат или коммититься.

### Release gate

Release workflow блокирует публикацию при отсутствии signing secrets, certificate fingerprint, защищённого version tag, точного совпадения tag с текущим `main`, успешной сборки, native binary integrity, корректной APK-подписи или pinned source/notices bundle.

**SBOM и license inventory gates удалены.** Стандартный CI и production Release не генерируют и не проверяют SBOM, не строят транзитивные license inventories и не требуют digest-bound human approval. Репозиторий не заявляет о выполнении полного аудита лицензий. Известные dependency declarations, lock-файлы, source pins, исходники и checked-in LICENSE/NOTICE сохранены для самостоятельного исследования. Остаточный ручной workflow и collector tooling удалены. SBOM/license inventory не является частью поддерживаемого CI или release процесса.

## 9. Лицензии и происхождение компонентов

Корневой Apache-2.0 распространяется только на first-party файлы, права на которые принадлежат правообладателям проекта. Сторонние компоненты сохраняют собственные условия:

- libXray wrapper — MIT;
- Xray-core — MPL-2.0; release packaging прикладывает source archive закреплённого upstream commit и checksum;
- Arti — upstream dual-license Apache-2.0 OR MIT;
- Lyrebird — upstream module tree содержит BSD notice blocks;
- AndroidX/Jetpack, Kotlin, coroutines и ZXing — известные прямые зависимости с собственными upstream license declarations.

Этот список не является полным транзитивным dependency inventory. Состав Rust crates Arti, Go modules Lyrebird, Android runtime graph и все вложенные AAR/native payloads не заявляются как полностью проаудированные. В CI/release нет автоматической генерации SBOM, транзитивной license inventory или digest-bound human approval. Исходники, версии, lock-файлы, source pins и доступные LICENSE/NOTICE материалы сохранены для самостоятельного исследования.

Подробный неполный список известных компонентов: `docs/THIRD_PARTY_NOTICES.md`; материалы поставки: `licenses/README.md`.

## 10. Проверки и ограничения

Тесты лежат в \`app/src/test\`. Критические группы: routing, Tor policy, runtime stop coordinator, subscription parsing, Observatory, local proxy security и diagnostic redaction.

CI run #96 на merge commit PR #6 и CI run #99 на ветке подготовки публикации завершились успешно. Эти результаты подтверждают только автоматические проверки соответствующих workflow. Они не подтверждают:
- запуск Arti/Lyrebird на физическом Android устройстве;
- работоспособность каждой Tor bridge topology;
- Wi-Fi ↔ Cellular handover;
- IPv4/IPv6 и DNS отсутствие обхода;
- kill switch и отсутствие сетевых утечек;
- production signing и install/upgrade acceptance.

Физические сценарии и packet capture ведутся отдельно по \`docs/FAIL_CLOSED_TEST_PLAN.md\`.
