# DROP//OFF Connect — план работ

Обновлено: 19 декабря 2026 года. Статусы разделяют реализованное поведение исходников и проверки, которые требуют физического устройства или реального production release.

## Текущая база

- Репозиторий: krakodjaba/dropoff-connect.
- Main baseline: кандидат P4.3.0 Runtime Recovery.
- Android application ID: digital.dropoff.mobile.
- versionName: 0.4.0-p4.3.0-runtime-recovery.
- versionCode: 20.
- Последний CI main: [run #50527304454 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50527304454), commit e27c8abe32b3d3af756f85fbcaae92e1b1dd76b0.
- PR release-tooling validation: [run #50526266367 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50526266367).
- Protected v* tag ruleset: активен.
- Production-signed GitHub Release: ещё не опубликован.
- Physical-device acceptance и gateway packet capture: ожидают выполнения.

## P0 — восстановление runtime и целостность импорта

Реализовано в текущем кандидате:

- [x] Отдельный локальный профиль share-links.
- [x] Объединение импортированных share-ссылок без удаления других subscription groups.
- [x] Дедупликация точных узлов и разрешение outbound tag collisions.
- [x] Сохранение активного профиля при добавлении новой HTTPS-подписки.
- [x] Обновление существующей subscription group только после успешных fetch и parse.
- [x] Сохранение старых узлов при неудачном обновлении подписки.
- [x] Hysteria2 endpoint extraction из settings.servers.
- [x] Координация остановки Xray и Arti.
- [x] Bounded emergency recovery для зависшей остановки runtime.
- [x] Unit tests, Debug APK и native integrity проходят в main CI.

Ожидают device acceptance:

- [ ] Tor startup failure → recovery → Observatory → reconnect без перезапуска приложения.
- [ ] Hold-to-reset в состояниях DISCONNECTED, STARTING, CONNECTED и ERROR.
- [ ] Повторный импорт VLESS и Hysteria2 с сохранением старых узлов.
- [ ] Добавление HTTPS-подписки при активном профиле без неявного переключения.
- [ ] HTTP и parse failures при refresh без удаления старых узлов.
- [ ] Обновление с предыдущей установленной версии без очистки данных.

## P1 — сетевой acceptance и fail-closed

- [ ] Packet capture на внешнем шлюзе для VLESS без Tor, Tor Direct, Proxy → Tor и Tor → Proxy.
- [ ] Проверка IPv4 и IPv6.
- [ ] UDP/TCP DNS, DoH и поведение resolver fallback.
- [ ] Wi-Fi ↔ cellular handover и потеря underlay.
- [ ] Убийство Arti и Lyrebird; fault injection для Xray stop и TUN close.
- [ ] Подтвердить, что отказ обязательного hop не приводит к direct egress.
- [ ] Проверить Vanilla Bridge, obfs4, Snowflake и WebTunnel на физическом устройстве и разных сетях.
- [ ] Фиксировать модель устройства, Android version, APK SHA-256, topology, PCAP и redacted runtime logs.

## P2 — безопасность и поддерживаемость

- [ ] Расширить ViewModel tests для profile import, refresh и startup rollback.
- [ ] Добавить integration coverage для Arti child lifecycle и Lyrebird helper cleanup.
- [ ] Проверить доступность локального Arti SOCKS listener из другого приложения на устройстве.
- [ ] Устранить reserve-then-release TOCTOU для портов или задокументировать остаточный риск.
- [ ] Проверить все log/diagnostic export paths на тестовых профилях с секретами.
- [ ] Проверить Android 9–17, OEM battery policies и VPN coexistence.
- [ ] Сверить privacy disclosures с наблюдаемыми сетевыми запросами и фактическим хранением данных.

## P3 — готовность публичного релиза

- [x] Публичный репозиторий, contribution и security documentation.
- [x] Apache-2.0 для допустимых first-party файлов; границы сторонних лицензий описаны.
- [x] Main CI собирает Debug APK и проверяет native payload integrity.
- [x] PR validation работает на GitHub-hosted runner, а не на постоянном maintainer runner.
- [x] Protected v* tag ruleset активен.
- [x] Tag-triggered production Release workflow собирает, подписывает и проверяет APK.
- [x] SBOM generation и транзитивные license-inventory gates удалены из default CI/release.
- [ ] Проверить production environment secrets и наличие offline backup signing key до первого релиза.
- [ ] Выполнить первый production-signed Release build и сверить signer fingerprint.
- [ ] Установить подписанный APK и проверить in-place update поверх предыдущей установки с тем же ключом.
- [ ] Завершить device acceptance и gateway packet capture.
- [ ] Опубликовать privacy notice по результатам фактических проверок.
- [ ] Подготовить пользовательский changelog и release notes.

## Политика релиза

Не создавать v* tag до завершения P1 network acceptance и publication checklist. Успешный CI подтверждает прохождение настроенных автоматических проверок, но не доказывает работу Tor transports на физическом устройстве, отсутствие утечек или доступность production signing secrets.
