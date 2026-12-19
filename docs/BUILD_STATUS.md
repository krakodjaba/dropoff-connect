# Статус сборки и проверок

Обновлено: 19 декабря 2026 года.

## Текущая база

| Параметр | Значение |
|---|---|
| Репозиторий | krakodjaba/dropoff-connect |
| Основная ветка | main |
| Версия-кандидат | 0.4.0-p4.3.0-runtime-recovery |
| versionCode | 20 |
| applicationId | digital.dropoff.mobile |
| minSdk / targetSdk | API 28 / API 36 |
| compileSdk | API 37.1 |
| ABI | arm64-v8a |
| Main CI | [run #50527304454 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50527304454) |
| Commit CI | e27c8abe32b3d3af756f85fbcaae92e1b1dd76b0 |
| PR validation | [run #50526266367 — SUCCESS](https://github.com/krakodjaba/dropoff-connect/actions/runs/50526266367) |
| Production tag ruleset | Активен для refs/tags/v* |
| Production-signed release | Ещё не выполнялся / не опубликован |
| Device acceptance | Ожидает выполнения |
| Gateway packet capture | Не выполнен |

## Последний main CI

Workflow: .github/workflows/android-ci.yml.

Run [#50527304454](https://github.com/krakodjaba/dropoff-connect/actions/runs/50527304454) завершился успешно на self-hosted Windows x64 runner TWS-Connect для указанного main commit.

Успешные шаги:

- [x] Checkout исходников.
- [x] Проверка JDK 21 и Android SDK Platform API 37.1.
- [x] Проверка синтаксиса выбранных PowerShell build/release scripts.
- [x] Unit tests.
- [x] Сборка Debug APK.
- [x] Проверка native runtime integrity в исходниках и упакованном APK.
- [x] Сохранение локальных build outputs и metadata на runner.
- [x] Загрузка Debug APK и build metadata как Actions artifact.

Uploaded artifact хранится семь дней; на runner остаются пять последних локальных сборок. Это Debug artifact, не production release.

## PR validation

Workflow: .github/workflows/release-pr-validation.yml.

Run [#50526266367](https://github.com/krakodjaba/dropoff-connect/actions/runs/50526266367) завершился успешно на GitHub-hosted Ubuntu для PR #30. Он проверил синтаксис release-related PowerShell scripts и собрал Debug APK. Это не запускает недоверенный PR-код на постоянном self-hosted Windows runner и не раскрывает production signing secrets.

## Production release pipeline

Workflow: .github/workflows/android-release.yml.

Workflow настроен на push тегов v*. Он требует активную защиту тега, точное совпадение tag и Gradle versionName, совпадение commit тега с текущим HEAD main, GitHub Actions environment production и signing secrets, успешную Release build, native integrity, APK signature и совпадение signer certificate SHA-256 pin.

Tag ruleset подтверждён как активный; он защищает refs/tags/v* от удаления, обновления и non-fast-forward изменений. GitHub connector не может читать значения secrets и полностью инспектировать environment-scoped configuration. Поэтому наличие и пригодность каждого signing secret, как и первый подписанный релиз, здесь не считаются независимо подтверждёнными.

## Что CI не проверяет

CI не устанавливает APK на физическое устройство, не проверяет Tor bootstrap и каждый bridge/pluggable transport, не тестирует реальный Wi-Fi/cellular handover, не выполняет packet capture на внешнем шлюзе, не доказывает leak resistance DNS/IPv4/IPv6, не подтверждает устойчивость Guard/Panic Wipe к root/forensics и не выполняет полный SBOM/transitive license audit.

Зелёный CI — необходимое доказательство автоматической сборки, но не device acceptance и не сертификат отсутствия сетевых утечек.
