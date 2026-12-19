# Чек-лист готовности к публикации

Чек-лист разделяет три разных статуса: публичная готовность репозитория, опубликованный pre-release APK и допуск приложения к стабильному релизу. Успешная сборка или подпись не заменяет device/network acceptance.

## 1. Публичная готовность репозитория

- [x] Публичный репозиторий: https://github.com/krakodjaba/dropoff-connect
- [x] README описывает актуальную версию P4.3.2, канал публикации и известные ограничения.
- [x] README не раскрывает внутренние параметры CI runner или signing environment.
- [x] Архитектура, contribution guide и security documentation доступны.
- [x] CHANGELOG отмечает P4.3.2 как опубликованный pre-release.
- [x] Security model и fail-closed plan не выдают незавершённую физическую приёмку за пройденную.
- [x] PR validation для обновлённого README завершилась успешно: [run #141](https://github.com/krakodjaba/dropoff-connect/actions/runs/50546024683).
- [x] Android CI на исходном кодовом baseline перед документационными обновлениями завершилась успешно: [run #43](https://github.com/krakodjaba/dropoff-connect/actions/runs/50544885090).
- [x] Защита version tags v* и release workflow используются для публикации версий.
- [ ] Проверить branch protection и required status checks для main через GitHub repository settings.

Документационные изменения после Android CI #43 не меняли исходники приложения или сборочную конфигурацию. Поэтому run #43 подтверждает последний проверенный application build baseline, но не является CI-запуском после каждого последующего docs-only commit.

## 2. Опубликованный P4.3.2 pre-release

- [x] Версия: 0.4.0-p4.3.2-runtime-recovery; versionCode 22.
- [x] GitHub Release опубликован как pre-release, не как stable.
- [x] Production-signed APK приложен к релизу.
- [x] SHA-256 checksum и общий SHA256SUMS приложены.
- [x] Build manifest приложен.
- [x] LICENSE/NOTICE материалы приложены.
- [x] Pinned Xray-core source archive и checksum приложены отдельно.
- [x] APK signature и signer fingerprint проверены release pipeline.
- [x] Проектный source snapshot не прикладывается как отдельный release asset.
- [ ] Установить APK на физическое Android-устройство и проверить fresh install.
- [ ] Проверить in-place update поверх предыдущей установки без очистки app data.
- [ ] Подтвердить безопасное резервное хранение постоянной signing identity и recovery-процедуру.

## 3. Device и network acceptance — блокирует stable release

- [ ] Установка на физическое Android-устройство и проверка fresh install.
- [ ] Проверка обновления без очистки app data.
- [ ] VLESS/Hysteria2 без Tor.
- [ ] Tor Direct.
- [ ] Proxy → Tor.
- [ ] Tor → Proxy.
- [ ] Vanilla Bridge, obfs4, Snowflake и WebTunnel.
- [ ] IPv4/IPv6 и DNS (UDP/TCP/DoH).
- [ ] Wi-Fi/cellular handover и потеря underlay.
- [ ] Fail-closed при сбоях Arti/Lyrebird/Xray/TUN.
- [ ] Gateway packet capture для критических топологий.
- [ ] Проверка экспортированных логов и diagnostics на утечки секретов.
- [ ] Проверка поведения аварийного runtime reset и дочерних процессов.
- [ ] Privacy notice на основе наблюдаемого поведения и фактических сетевых проверок.

## 4. Исходники и third-party notices

- [x] Корневой LICENSE сохранён.
- [x] Известные upstream LICENSE/NOTICE и сведения о версиях сохранены.
- [x] Dependency declarations, source pins и доступные lock/source metadata сохранены.
- [x] Pinned Xray-core source delivery включён в release pipeline.
- [x] Автоматическая генерация SBOM и blocking transitive license-inventory gates не входят в CI/release.
- [x] Документация прямо указывает, что полный SBOM и полный аудит лицензий не заявляются.
- [ ] Повторно проверить применимые upstream notices и pinned Xray-core source commit при обновлении bundled runtime components.

## 5. Решение о публикации

**Репозиторий можно публично указывать** как open-source проект в активной разработке с опубликованным P4.3.2 pre-release.

**Stable release пока не разрешён.** До него необходимо завершить физическую device acceptance, полную матрицу routing topologies, fault-injection и gateway packet-capture review. Не использовать формулировки «no-leak», «полностью безопасен» или «прошёл независимый аудит» без соответствующих доказательств.

Успешные CI, APK signing и наличие опубликованного pre-release подтверждают сборочную и release-процедуру, но не доказывают отсутствие сетевых утечек.
