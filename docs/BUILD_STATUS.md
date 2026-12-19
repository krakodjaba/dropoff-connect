# Статус сборки и проверок

## Текущая базовая версия

| Параметр | Значение |
|---|---|
| Основная ветка | `main` |
| Последний merge | PR #6 — P4.3.0 Runtime Recovery |
| Merge commit | `1bd7254e90900f1ea3d77e72a5e09262d07f352fc030630c49d42ec715516794` |
| Версия-кандидат | `0.4.0-p4.3.0-runtime-recovery` |
| versionCode | `20` |
| applicationId | `digital.dropoff.mobile` |
| CI на main | [run #96 — SUCCESS](https://github.com/krakodjaba/dropoff-mobile-v2/actions/runs/50320134452) |
| Public readiness PR | [PR #7](https://github.com/krakodjaba/dropoff-mobile-v2/pull/7), Draft |
| CI public readiness | [run #99 — SUCCESS](https://github.com/krakodjaba/dropoff-mobile-v2/actions/runs/50321055017) |
| Runner | TWS / Windows / X64; JDK 21; Android SDK API 37.1 |
| Build artifact | [dropoff-mobile-build-96](https://github.com/krakodjaba/dropoff-mobile-v2/actions/runs/50320134452/artifacts/17237725787) |
| Device diagnostics | [android-device-diagnostics-96](https://github.com/krakodjaba/dropoff-mobile-v2/actions/runs/50320134452/artifacts/17236552732) |
| Production release | не опубликован; release workflow подготовлен, signing secrets отсутствуют |
| Установка и device acceptance | не подтверждены |
| Packet capture | не выполнен |

P4.3.0 уже находится в `main`, но остаётся версией-кандидатом. Успешный CI подтверждает только автоматические проверки workflow; он не доказывает корректную работу VPN-топологий на физическом устройстве и отсутствие сетевых утечек.

## Результат CI run #96

На merge commit PR #6 успешно завершены:
- проверка локального JDK/Android SDK;
- синтаксическая проверка PowerShell scripts;
- unit tests;
- сборка Debug APK;
- проверка целостности Arti/Lyrebird в исходниках и APK;
- сохранение build outputs на TWS;
- сбор и загрузка диагностического artifact;
- загрузка build artifact.

Artifact — это результат CI, а не production Release. В нём находится Debug APK и материалы сборки; автоматическая публикация GitHub Release отключена. Срок хранения build artifact ограничен настройкой workflow.

## Что проверяет текущий CI

Workflow: `.github/workflows/android-ci.yml`.

1. Запускается на self-hosted Windows X64 runner TWS.
2. Проверяет JDK 21 и Android SDK Platform API 37.1.
3. Проверяет синтаксис PowerShell scripts.
4. Выполняет unit tests, Debug APK build и native integrity verification.
5. Сохраняет build outputs в `%USERPROFILE%\\dropoff-mobile-builds\\<run>-<attempt>`.
6. Best-effort собирает ADB diagnostics.
7. Загружает build и diagnostics как разные Actions artifacts.

Внешние fork PR не исполняются на maintainer self-hosted runner. GitHub-hosted runner fallback не настроен. CI не устанавливает APK автоматически и не выполняет packet capture.

## Подготовлено в release/public-readiness

- `ARCHITECTURE.md` описывает runtime, trust boundaries, release flow, signing и license boundaries.
- В APK сохранён экран «Открытые лицензии»; Gradle копирует доступные checked-in LICENSE/NOTICE assets.
- Gradle CycloneDX plugin и автоматическая генерация SBOM удалены из build path.
- Автоматическая транзитивная license inventory и fail-closed license approval gate удалены из CI и production release workflow.
- Остаточный ручной native dependency-analysis workflow и связанные скрипты удалены; license/SBOM inventory не является release prerequisite.
- Tag-triggered Release workflow проверяет protected tag, точное совпадение с текущим `main`, signing fingerprint, сборку, native binary integrity и APK signature.
- Release включает checked-in LICENSE/NOTICE, notices archive и pinned Xray-core source archive. Полный dependency license audit и полный SBOM не заявляются.
- В рамках этой работы keystore не генерировался; состояние production secrets и environment protection отдельно не проверялось; tag не создан.

## Что остаётся незавершённым

### Device acceptance и сеть
- [ ] Установка на физическое Android-устройство и проверка обновления поверх предыдущей версии.
- [ ] VLESS без Tor.
- [ ] Tor Direct.
- [ ] Proxy → Tor.
- [ ] Tor → Proxy.
- [ ] Vanilla Bridge, obfs4, Snowflake и WebTunnel.
- [ ] Wi-Fi ↔ Cellular handover.
- [ ] IPv4/IPv6 и DNS.
- [ ] Kill switch, аварийный сброс и cleanup Arti/Lyrebird child processes.
- [ ] Packet capture на внешнем шлюзе для всех критических топологий.
- [ ] Проверка redaction диагностических логов.

### Публичная поставка
- [ ] Проверить и поддерживать применимые LICENSE/NOTICE для фактически распространяемых компонентов; полный аудит не заявлен.
- [ ] Проверить актуальность pinned Xray-core source delivery по MPL-2.0.
- [x] Сохранены root LICENSE, third-party notices, известные upstream license texts и source pins.
- [x] Удалены SBOM generation, транзитивные license inventory и human-approval gates из CI/release path. Остаточный ручной pipeline также удалён.
- [ ] Privacy notice, основанный на проверке фактических сетевых запросов и локального хранения.
- [ ] Создать production keystore локально, загрузить Actions secrets, настроить protected `production` environment и проверить offline backup.
- [ ] Выполнить Release build с production signing и проверить signer fingerprint.
- [ ] Проверка подписи через `apksigner`, SHA-256, source commit и provenance.
- [ ] Changelog, release notes, source archive и checksum bundle.

## Public repository и public release

Это две разные контрольные точки:

- **Public repository** — исходники можно безопасно открыть для чтения и контрибьюций после аудита Git history, веток, конфигураций и секретов.
- **Public release** — подписанный APK можно распространять после device acceptance, packet capture, privacy review, notices и production signing.

Ни один из этих статусов пока не следует считать автоматически достигнутым.
