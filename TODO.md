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

- [x] Русскоязычный README, Architecture и TODO обновлены.
- [x] Добавлены инструкции для контрибьюторов и шаблоны Issue/PR.
- [x] Добавлена политика ответственного сообщения об уязвимостях.
- [x] Выбрана Apache-2.0 для first-party code; сторонние компоненты сохраняют собственные лицензии.
- [x] Сохранены известные LICENSE/NOTICE тексты, версии зависимостей, lock-файлы, source pins и исходники.
- [x] SBOM generation, transitive license inventory и digest-bound human approval удалены из default CI/release path.
- [x] Optional native dependency-analysis tooling оставлен отдельно для ручного исследования; он не является release gate.
- [x] Tag-release pipeline публикует только production-signed Release APK и проверяет подпись/native binary integrity.
- [ ] Проверить, что применимые LICENSE/NOTICE и соответствующий Xray-core MPL source delivery актуальны для фактически поставляемого бинарника.
- [ ] Включить GitHub Discussions и выбрать официальный адрес донатов; пока не добавлять неподтверждённые ссылки.
- [ ] Подготовить скриншоты, changelog, privacy notice и страницу релиза.
- [ ] Перевести оставшиеся исторические документы P1–P3 на русский язык.

## Открытые вопросы перед публикацией

1. Донат-платформа/ссылка не выбрана.
2. Полный транзитивный аудит лицензий не выполнялся и не заявляется; получатели могут самостоятельно изучить исходники, версии зависимостей и upstream notices.
3. Device acceptance и packet capture не выполнены; зелёный CI не заменяет эти проверки.
4. Production signing/release readiness необходимо подтвердить на актуальном commit и runner перед созданием version tag.
