# План работ DROP//OFF Mobile

Обновлено: 18.12.2026. Статусы относятся к исходникам и подтверждённым проверкам, а не к намерениям.

## Текущая линия

- База main: 0.4.0-p4.2.0-ui-polish, versionCode 19.
- Базовый CI на main: run [#47](https://github.com/krakodjaba/dropoff-mobile-v2/actions/runs/50306051267) — SUCCESS для commit b0d0d7552d56e72612f9c6c4510214172bfcc4e18c4890509f26348621eab1f8.
- Рабочая ветка: fix/runtime-reset-import-preservation.
- PR: [#6](https://github.com/krakodjaba/dropoff-mobile-v2/pull/6), Draft.
- Кандидат: 0.4.0-p4.3.0-runtime-recovery, versionCode 20.
- CI P4.3.0: SUCCESS, run [#50312136902](https://github.com/krakodjaba/dropoff-mobile-v2/actions/runs/50312136902).
- Debug APK собран и SHA-256 проверен; физическая установка и smoke test ещё не выполнены.

## P0 — восстановление runtime и целостность импорта

- [x] Зафиксирована причина destructive share-link import: старый код перезаписывал KEY_NODES и удалял KEY_GROUPS, KEY_SELECTED_GROUP, URL и metadata.
- [x] Добавлена политика объединения локальных узлов с дедупликацией outbound и разрешением tag collision.
- [x] Share links выделены в отдельный локальный профиль; удалённые HTTPS-подписки не очищаются.
- [x] Добавление новой подписки сохраняет активный профиль; legacy standalone nodes мигрируют в локальную группу.
- [x] Hysteria2/Hysteria endpoint extraction из settings.servers; добавлены unit tests.
- [x] Успешный rollback после ошибки запуска переводит состояние в DISCONNECTED, если Xray, Arti и TUN очищены.
- [x] Добавлен 5-секундный hold основной кнопки для аварийного сброса runtime.
- [x] Unit tests, Debug APK build и native integrity verification прошли на TWS.
- [ ] На устройстве проверить: Tor startup failure → повторный Observatory → повторное подключение без перезапуска приложения.
- [ ] Проверить hold 5 секунд в состояниях DISCONNECTED, STARTING, CONNECTED и ERROR; убедиться, что UI честно отражает завершение процесса.
- [ ] Проверить повторный импорт VLESS и Hysteria2: старые узлы остаются, новые появляются в локальном профиле.
- [ ] Проверить добавление HTTPS-подписки при активном профиле: активный профиль не переключается, новая группа появляется в списке.
- [ ] Проверить refresh существующей подписки: при HTTP/parse error старые узлы сохраняются.
- [ ] Проверить миграцию данных с предыдущей версии приложения без очистки данных.

## P1 — сетевой acceptance

- [ ] Packet capture на физическом шлюзе для Tor Direct, Proxy → Tor, Tor → Proxy и VLESS без Tor.
- [ ] IPv4/IPv6, UDP/TCP DNS, DoH и поведение при потере underlay.
- [ ] Fault injection: kill Arti, kill Lyrebird, Xray stop failure, TUN close failure, disconnect during startup.
- [ ] Проверить, что mandatory-hop failure не приводит к direct fallback.
- [ ] Проверить Snowflake и WebTunnel на реальном Android-устройстве и нескольких сетях.
- [ ] Зафиксировать модель/версию Android, версию APK, topology, PCAP, runtime logs и SHA-256 тестируемого APK.

## P2 — качество и поддерживаемость

- [ ] Увеличить покрытие тестами ViewModel import semantics и VPN startup rollback.
- [ ] Добавить интеграционные тесты для Arti child lifecycle и Lyrebird helper.
- [ ] Проверить доступность SOCKS Arti с другого приложения того же устройства; документировать residual risk.
- [ ] Устранить reserve-then-release TOCTOU для локальных портов либо задокументировать ограничение.
- [ ] Проверить redaction всех export/log paths на реальных конфигурациях с секретами.
- [ ] Проверить compatibility matrix Android 9–17, OEM battery restrictions и VPN coexistence.

## P3 — публикация открытого проекта

- [x] Русскоязычный README, Architecture и TODO обновлены в этой ветке.
- [x] Добавлены инструкции для контрибьюторов и шаблоны Issue/PR.
- [x] Добавлена политика ответственного сообщения об уязвимостях.
- [ ] Выбрать и добавить LICENSE. Рекомендация для обсуждения: Apache-2.0 (явный patent grant); окончательное решение — за владельцем.
- [ ] Сгенерировать полный SBOM и транзитивный license inventory для libXray, Arti, Lyrebird и Android-зависимостей.
- [ ] Проверить, что обязательные LICENSE/NOTICE не исключаются из распространяемого APK без альтернативного способа их предоставить.
- [ ] Подготовить release signing key в защищённом хранилище и проверить воспроизводимый release build.
- [ ] Перестроить tag-release pipeline: публиковать только production-signed Release APK, а не Debug APK.
- [ ] Включить GitHub Discussions и выбрать официальный адрес донатов; пока не добавлять неподтверждённые ссылки.
- [ ] Подготовить скриншоты, changelog, privacy notice и страницу релиза.
- [ ] Перевести оставшиеся исторические документы P1–P3 на русский язык.

## Блокирующие публикацию вопросы

1. Лицензия проекта отсутствует. Без неё нельзя корректно объявлять репозиторий open source.
2. Донат-платформа/ссылка не выбрана.
3. Автоматический GitHub Release отключён до готовности production signing pipeline. Текущий CI предназначен для проверки и Debug build.
4. P4.3.0 требует физического device acceptance и packet capture; зелёный CI не заменяет эти проверки.
