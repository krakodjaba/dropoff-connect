# Чек-лист подготовки к публикации

## Репозиторий и сообщество

- [x] Русскоязычный README, архитектура и план работ.
- [x] CONTRIBUTING, SECURITY и шаблоны Issue/PR.
- [x] Добавлен корневой LICENSE Apache-2.0 для first-party code; границы лицензии описаны в README и THIRD_PARTY_NOTICES.
- [ ] Перевести репозиторий из private в public после утверждения лицензии и release policy.
- [ ] Включить GitHub Discussions.
- [ ] Включить GitHub Private Vulnerability Reporting.
- [x] Добавлен CODEOWNERS.
- [ ] Настроить branch protection для main: PR review, обязательный CI check, запрет force-push и удаления.
- [ ] Подключить Dependabot/Renovate и проверку уязвимостей зависимостей.
- [ ] Определить официальный канал поддержки и правила донатов.
- [ ] Добавить публичную дорожную карту и release cadence.

## Качество и безопасность

- [x] Unit tests прошли на self-hosted TWS (run #50312136902).
- [x] Debug APK собран, SHA-256 проверен, APK Signature Scheme v2 подтверждена.
- [ ] P4.3.0 smoke test на физическом Android-устройстве — ADB runner не обнаружил подключённого устройства.
- [ ] Packet capture: Tor Direct, Proxy → Tor, Tor → Proxy, VLESS без Tor.
- [ ] IPv4/IPv6, DNS, Wi-Fi/cellular handover и fail-closed fault injection.
- [ ] Проверка Arti/Lyrebird child process cleanup после аварийного сброса.
- [x] Первичная инвентаризация прямых зависимостей и upstream-лицензий; см. docs/THIRD_PARTY_NOTICES.md.
- [x] Добавлен CycloneDX Gradle plugin 3.6.1 и задача генерации aggregate app dependency SBOM (direct + transitive).
- [x] Добавлен direct native component inventory (не полный SBOM).
- [ ] Полный SPDX/CycloneDX SBOM, транзитивный Rust/Go license inventory и проверка состава AAR/APK.
- [x] Добавлен экран приложения «Открытые лицензии»; Gradle вкладывает известные license assets в APK, Release integrity task проверяет их наличие.
- [ ] Дополнить assets полными upstream Arti/Lyrebird/transitive LICENSE/NOTICE текстами и сформировать полный distribution bundle.
- [ ] Опубликовать исходный код Xray-core соответствующей версии/commit вместе с MPL-2.0 notices и инструкцией получения для пользователей бинарного приложения.
- [ ] Проверка redaction логов и отсутствие секретов в artifacts.
- [ ] Privacy notice: какие данные остаются локально, какие передаются провайдеру.

## Релиз

- [x] Добавлен локальный signing bootstrap и загрузка keystore в GitHub Actions Secrets.
- [ ] Создать production keystore на машине владельца, проверить две offline backup-копии и загрузить secrets.
- [x] Добавлен tag-triggered Release workflow с production environment и certificate fingerprint pin.
- [ ] Настроить GitHub `production` environment approvals и tag ruleset.
- [ ] Выполнить Release build с production signing на TWS runner.
- [ ] Проверка подписи, versionCode, SHA-256 и соответствия source commit.
- [ ] Workflow публикует только Release APK, не Debug APK.
- [x] Добавлен fail-closed license gate для tag workflow.
- [ ] Сформировать native transitive SBOM, upstream Arti/Lyrebird license texts, заполнить license review и human approval; gate пока намеренно блокирует публикацию.
- [ ] Changelog, release notes, source archive и checksums.
- [ ] Проверка установки/обновления поверх предыдущей версии без потери профилей.
- [ ] Проверка удаления и миграции данных.

## Открытые решения владельца

1. Донат-платформа и ссылка.
2. Разрешить ли GitHub Discussions и кто будет модератором.
3. Политика поддержки старых Android/API и периодичность релизов.

- [ ] Проверить, что fork PR не исполняется на TWS и что внутренние trusted branches доступны сопровождающим.
