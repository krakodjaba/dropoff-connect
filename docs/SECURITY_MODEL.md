# Модель безопасности DROP//OFF Mobile

Документ описывает фактические механизмы исходников и границы их гарантий. Он не является сертификатом безопасности или доказательством отсутствия сетевых утечек.

## Защищаемые активы

- URL подписки (bearer secret), node credentials, UUID/Reality-параметры.
- Локальные настройки DNS, маршрутизации, Tor bridge и proxy chain.
- TUN descriptor и состояние Xray/Arti/Lyrebird.
- Временные SOCKS credentials и loopback endpoints.
- Guard verifier/lockout state, диагностические журналы и ключ подписи релизов.

## Контроли, присутствующие в исходниках

- Подписки загружаются по HTTPS; redirect и размер ответа ограничиваются.
- Локальные секреты хранятся через AES-GCM с ключом Android Keystore.
- Android backup и cleartext traffic отключены.
- Сокеты libXray защищаются через VpnService.protect().
- Per-app routing строится через явные allowlist/denylist режимы.
- Tor запускается через Arti child process; managed transports обслуживает Lyrebird.
- Proxy → Tor использует временный SOCKS5 username/password underlay.
- Локальные журналы ограничены по размеру; редактирование секретов — best effort.
- Arti/Lyrebird binaries закреплены SHA-256 Git blob pins; Gradle проверяет исходные файлы и APK entries.
- RuntimeStopCoordinator пытается остановить Xray и Arti независимо и не закрывает TUN при неподтверждённой остановке компонентов.
- В линии P4.3.x Runtime Recovery реализованы force-stop Arti и bounded fallback для встроенного Xray; если штатная остановка зависает, процесс приложения может быть завершён для прекращения native Xray. Это recovery-поведение требует проверки на целевом физическом устройстве и не считается доказательством fail-closed без packet capture.

## Жизненный цикл и fail-closed

Обычная остановка сохраняет TUN, если Xray или Arti не подтвердили остановку. Это уменьшает риск прямого обхода маршрута при частичной очистке, но может оставить пользователя без сети до повторной остановки или аварийного сброса.

Аварийный сброс — отдельный recovery-механизм, а не обычная кнопка disconnect. При невозможности подтвердить остановку Xray приложение завершает собственный процесс; Android освобождает его TUN descriptor. После этого пользователь должен заново открыть приложение. Публичный Android API не позволяет обычному приложению вызвать системный forceStopPackage() для себя.

## Известные ограничения

- Arti SOCKS listener loopback-only; Arti 2.9.0 в используемой конфигурации не предоставляет проверенную SOCKS username/password защиту. Сканирующее приложение на том же устройстве может обнаружить listener.
- Порт выделяется по схеме reserve-then-release; остаётся короткое TOCTOU окно до bind.
- Процессы приложения работают в пределах обычной Android sandbox/UID; отдельные network namespaces не создаются.
- Системный VPN интерфейс и VPN notification не скрываются от Android и других приложений через неподдерживаемые обходы.
- Guard — локальный app-level lock, не аппаратная аутентификация и не защита от root.
- Panic Wipe выполняет логическое удаление sandbox-данных и Keystore alias, но не forensic overwrite flash.
- Redaction логов best effort; перед публикацией диагностический архив необходимо проверять вручную.
- Наличие Tor/bridge/PT настроек не доказывает успешный bootstrap. Нужна проверка на реальном устройстве.
- Нельзя заявлять no-leak без PCAP на физическом шлюзе и fault-injection тестов.

## Требуемые проверки до стабильного релиза

- Полная матрица Tor Direct / Proxy → Tor / Tor → Proxy.
- IPv4/IPv6 и DNS (UDP/TCP/DoH).
- Убийство Arti/Lyrebird, сбой Xray stop и TUN close.
- Повторное подключение после неудачного startup rollback.
- Аварийный сброс на устройстве и проверка дочерних процессов.
- Сканирование локальных портов с другого приложения того же устройства.
- Проверка содержимого логов и экспортируемых диагностических архивов.
