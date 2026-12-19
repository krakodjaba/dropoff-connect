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
- [x] Автоматическая генерация и проверка SBOM удалены из стандартного CI и production release workflow.
- [x] Необязательный native dependency-analysis workflow оставлен для ручного исследования; он не является release gate.
- [x] Удалены транзитивные license inventory и digest-bound human approval из release gates. Полный аудит лицензий не заявляется.
- [x] Добавлен экран приложения «Открытые лицензии»; Gradle вкладывает известные license assets в APK, Release integrity task проверяет их наличие.
- [x] Сохранены checked-in LICENSE/NOTICE assets, экран «Открытые лицензии» и notices-bundle preparation; release workflow не требует сгенерированных inventories.
- [x] Release workflow формирует pinned Xray-core source archive и SHA-256 рядом с MPL-2.0 notices. [ ] Проверить официальный generated artifact перед публикацией.
- [ ] Проверка redaction логов и отсутствие секретов в artifacts.
- [ ] Privacy notice: какие данные остаются локально, какие передаются провайдеру.

## Релиз

- [x] Добавлен локальный signing bootstrap и загрузка keystore в GitHub Actions Secrets.
- [x] Создан постоянный production keystore v2, fingerprint закреплён, пять signing secrets загружены в `production` environment. [ ] Подтвердить две зашифрованные offline backup-копии keystore и паролей.
- [x] Добавлен tag-triggered Release workflow с production environment и certificate fingerprint pin.
- [x] `production` environment ограничен тегами `v*`; tag ruleset активен и блокирует update/delete. Required reviewers намеренно отключены по решению оператора; администраторский bypass environment оставлен включённым.
- [ ] Выполнить Release build с production signing на TWS runner.
- [ ] Проверка подписи, versionCode, SHA-256 и соответствия source commit.
- [ ] Workflow публикует только Release APK, не Debug APK.
- [x] SBOM, license inventory и human approval gates удалены из tag workflow.
- [x] `native-sbom.yml` оставлен как необязательный ручной инструмент исследования. Его результаты не используются CI или production release workflow и не являются подтверждением полного аудита.
- [ ] Подготовить changelog и release notes. [x] Release workflow генерирует source archive, SHA256SUMS и BUILD-MANIFEST.
- [ ] Проверка установки/обновления поверх предыдущей версии без потери профилей.
- [ ] Проверка удаления и миграции данных.

## Открытые решения владельца

1. Донат-платформа и ссылка.
2. Разрешить ли GitHub Discussions и кто будет модератором.
3. Политика поддержки старых Android/API и периодичность релизов.

- [ ] Проверить, что fork PR не исполняется на TWS и что внутренние trusted branches доступны сопровождающим.
