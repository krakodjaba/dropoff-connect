# Сборка, подпись и выпуск релизов

Production tag workflow уже присутствует в репозитории. Первый подписанный релиз остаётся операционной проверкой всей release-инфраструктуры.

## 1. Матрица сборки

| Событие | Workflow | Runner | Результат |
|---|---|---|---|
| PR в main | .github/workflows/release-pr-validation.yml | GitHub-hosted Ubuntu | Проверка PowerShell scripts и Debug APK |
| Push в main | .github/workflows/android-ci.yml | Self-hosted Windows x64 runner TWS-Connect | Unit tests, Debug APK, native integrity, CI artifact |
| Push защищённого тега v* | .github/workflows/android-release.yml | Self-hosted Windows x64 runner, environment production | Production-signed Release APK и GitHub Release |

Постоянный self-hosted runner для main CI должен быть изолирован от личных файлов и посторонних задач. PR-код проверяется на GitHub-hosted infrastructure. Не запускай недоверенные PR на постоянном runner.

## 2. Локальная Debug-сборка

Требования: Windows 10/11 x64, JDK 21, Android SDK Platform API 37.1 и Platform Tools, интернет для загрузки незакэшированных Gradle distributions/dependencies.

    .\scripts\build-ui.ps1

Скрипт выполняет unit tests, собирает Debug APK и проверяет pinned native payload Arti/Lyrebird. Gradle также проверяет bundled libXray AAR. Обычная упаковка использует checked-in/pinned ARM64 binaries; намеренная пересборка Arti/Lyrebird требует native toolchain.

## 3. Production signing identity

Приложение использует постоянный production PKCS12 keystore. Нельзя генерировать новый ключ для каждого релиза: Android не примет in-place update, если сертификат подписи изменится при том же application ID.

Release workflow ожидает следующие environment-scoped secrets в GitHub Settings → Environments → production:

| Secret | Назначение |
|---|---|
| DROP_OFF_KEYSTORE_BASE64 | Base64-encoded PKCS12 keystore |
| DROP_OFF_KEYSTORE_PASSWORD | Пароль keystore |
| DROP_OFF_KEY_ALIAS | Alias ключа подписи |
| DROP_OFF_KEY_PASSWORD | Пароль private key |
| DROP_OFF_SIGNING_CERT_SHA256 | Ожидаемый SHA-256 fingerprint сертификата |

Private keystore временно материализуется в RUNNER_TEMP. Gradle получает путь к файлу и signing variables через job environment. Workflow проверяет APK signature и сравнивает fingerprint с закреплённым secret. Временный keystore удаляется в cleanup step с условием always().

Скрипт bootstrap: scripts/setup-release-signing.ps1. Он создаёт новый ключ и загружает secrets через GitHub CLI. **Не запускай его повторно, если постоянный production keystore уже существует.** Выбор нового каталога может создать другую signing identity. Храни минимум две зашифрованные offline backup-копии PKCS12 и пароля. GitHub Secrets не являются резервной копией.

Значения secrets недоступны для чтения через repository API. Успешный production release run — окончательная операционная проверка environment, runner и secrets.

## 4. GitHub environment и защита тегов

Release job объявляет GitHub Actions environment production. Его environment-scoped secrets не доступны PR validation и обычному main CI.

В репозитории подтверждён активный tag ruleset **Protect production version tags** для refs/tags/v*. Он запрещает удаление, обновление и non-fast-forward изменения. Теги — неизменяемые ссылки релизов; нельзя перемещать или повторно использовать опубликованный version tag.

Перед первым релизом проверь в Settings → Environments → production:

- environment существует и содержит пять secrets из таблицы;
- deployment restrictions разрешают нужные v* release tags;
- runner access и environment policy соответствуют release policy;
- keystore и пароль имеют зашифрованные offline backups.

Connector не может инспектировать значения secrets. Не вставляй их в Issues, PR, логи или чат.

## 5. Версия и правила тега

Версия приложения задаётся в app/build.gradle.kts. Тег должен быть строго равен v плюс versionName.

Текущий кандидат:

    versionName = 0.4.0-p4.3.0-runtime-recovery
    release tag = v0.4.0-p4.3.0-runtime-recovery

Это prerelease candidate, а не стабильный v0.4.0. Не создавай тег до device acceptance и выполнения publication checklist.

Тег должен указывать на точный текущий commit main. Если main продвинется после создания тега, workflow отклонит релиз. Создавай тег только после зелёного CI и фиксации исходного commit для выпуска.

Пример процедуры после утверждения релиза:

    git checkout main
    git pull --ff-only origin main
    git status --short
    git rev-parse HEAD
    git tag -a v0.4.0-p4.3.0-runtime-recovery -m "DROP//OFF Connect 0.4.0-p4.3.0-runtime-recovery"
    git push origin v0.4.0-p4.3.0-runtime-recovery

Не выполняй этот пример до формального одобрения кандидата к выпуску.

## 6. Release workflow

Workflow: .github/workflows/android-release.yml.

Он запускается только при push тега v*; проверяет формат и защиту тега, точный current main commit и Gradle versionName; проверяет JDK 21 и Android SDK Platform API 37.1; подготавливает pinned Xray-core source archive и notices; материализует PKCS12 keystore во временный каталог runner; выполняет unit tests и Release build; проверяет native payload в APK; проверяет подпись через apksigner; сравнивает signer certificate SHA-256; формирует checksums, build manifest и source/notices assets; создаёт draft GitHub Release, загружает assets и публикует его; затем удаляет временный signing material.

Gradle Release packaging fail-closed, если отсутствуют signing environment variables или файл keystore. Неподписанный Release APK не должен создаваться.

## 7. Ожидаемые release assets

- dropoff-connect-release.apk — production-signed APK;
- dropoff-connect-release.apk.sha256 и SHA256SUMS.txt;
- BUILD-MANIFEST.txt — repository, tag, version, source commit, signing fingerprint и workflow run;
- dropoff-connect-source.zip;
- THIRD_PARTY_NOTICES.md и first-party license text;
- pinned Xray-core MPL-2.0 source archive и checksum.

Debug APK не загружается в production Releases.

## 8. Политика SBOM и license inventory

Автоматическая генерация SBOM, транзитивные license inventories и связанные blocking approval gates намеренно отсутствуют в PR validation, main CI и production release. Проект не заявляет полный SBOM или полный аудит транзитивных лицензий.

В репозитории сохраняются declarations и версии зависимостей, wrapper configuration, доступные lock/source metadata, native/AAR hash pins, исходники и известные LICENSE/NOTICE. Pinned Xray-core source-delivery step сохранён. Эти материалы не являются исчерпывающим аудитом зависимостей.

## 9. Правила безопасности релиза

- Не коммитить keystore, private key, signing password или signing properties.
- Не загружать private signing material в workflow artifacts или release assets.
- Не ротировать signing key без плана Android update/migration.
- Не переиспользовать, перемещать или удалять защищённый release tag.
- Не публиковать Debug APK как production build.
- Не создавать version tag до прохождения main CI и device acceptance.
- Не представлять зелёный CI как доказательство отсутствия сетевых утечек.
