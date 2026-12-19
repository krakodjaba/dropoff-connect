# Сборка, подпись и выпуск DROP//OFF Connect

## 1. Debug CI

Обычная сборка выполняется на Windows 10/11 x64 с JDK 21 и Android SDK Platform API 37.1:

```powershell
.\scripts\build-ui.ps1
```

Скрипт запускает unit tests, собирает Debug APK и проверяет Arti/Lyrebird native payload. Workflow `.github/workflows/android-ci.yml` выполняется на self-hosted Windows X64 runner. Debug APK и минимальные build metadata загружаются как Actions artifact. Debug APK не является production Release.

## 2. Production signing key

Для sideload distribution используется один постоянный production PKCS12 keystore. Не генерируйте новый ключ для каждого релиза: Android не позволит установить обновление поверх существующей установки при смене сертификата подписи.

Keystore хранится вне Git и передаётся workflow через GitHub Actions Secrets. Runner временно материализует его в `RUNNER_TEMP` и удаляет в cleanup step. Не помещайте keystore, пароли или private keys в репозиторий, release assets, Actions artifacts или build cache.

Создание ключа и настройка secrets выполняются владельцем проекта:

```powershell
gh auth login
.\scripts\setup-release-signing.ps1
```

Скрипт создаёт PKCS12 keystore, экспортирует публичный сертификат, проверяет keystore и загружает signing secrets. Сделайте минимум две зашифрованные offline-копии keystore и пароля в раздельных защищённых местах. GitHub Secret не является backup.

## 3. GitHub production environment

Перед первым релизом вручную настройте GitHub Settings → Environments → `production`:
- required reviewer;
- ограничения deployment;
- доступ signing secrets только production workflow;
- tag ruleset для `v*`, запрещающий force-update и удаление тегов.

Управление environment protection rules и secrets не входит в автоматизацию этого репозитория.

## 4. Release build

Локальный проверочный запуск после настройки signing environment:

```powershell
.\scripts\release.ps1
```

Скрипт требует signing variables и keystore, запускает unit tests, проверяет JUnit XML, собирает Release APK через `:app:verifyReleaseApkNativeIntegrity`, проверяет подпись через `apksigner` и создаёт SHA-256 sidecar. Без signing credentials production Release должен завершаться ошибкой. Debug CI не требует production credentials.

## 5. Tag-driven publication

Workflow: `.github/workflows/android-release.yml`.

Tag должен соответствовать `v<versionName>` из `app/build.gradle.kts`. Workflow:
1. запускается только при push tag `v*`;
2. использует GitHub environment `production`;
3. проверяет защиту тега, совпадение tag с текущим main commit и versionName;
4. проверяет JDK/Android SDK;
5. временно материализует signing keystore;
6. готовит Xray-core source archive с точным pinned MPL-2.0 commit и notices bundle;
7. собирает Release APK и проверяет native payload, подпись и signer fingerprint;
8. создаёт draft GitHub Release, загружает APK, source, notices и checksums, затем публикует Release;
9. удаляет временный keystore.

Workflow не создаёт tag автоматически. Tag создаёт владелец после проверки изменений, прохождения CI и device acceptance.

## 6. SBOM и license inventory policy

Автоматическая генерация SBOM, транзитивные license inventories, их проверка и human approval **не входят** в Android CI, PR validation или production release gate. В репозитории не заявляется полный SBOM или полный аудит лицензий.

При этом сохраняются:
- исходный код и версии зависимостей;
- Gradle declarations и wrapper;
- Cargo.lock, Go module metadata и другие upstream source pins, если они используются сборкой;
- SHA-256 pins нативных бинарных компонентов;
- LICENSE/NOTICE/COPYING и checked-in license texts;
- публичные third-party notices;
- подготовка pinned Xray-core source archive, необходимая для соответствующей MPL-2.0 source-delivery обязанности.

Наличие отдельных license texts или notices не является утверждением о полном анализе всех транзитивных зависимостей. Не описывайте эти материалы как exhaustive inventory, SBOM или legal audit.

## 7. Release assets

Успешный GitHub Release должен содержать:
- production-signed APK;
- SHA-256 sidecar и `SHA256SUMS.txt`;
- `BUILD-MANIFEST.txt` с source commit, tag, workflow и signer fingerprint;
- DROP//OFF source archive;
- `THIRD_PARTY_NOTICES.md` и относящиеся к распространению license materials;
- Xray-core source archive точного pinned commit под MPL-2.0.

## 8. Запреты

- Не публиковать Debug APK как production.
- Не коммитить keystore, passwords, private keys или signing properties.
- Не менять signing key без плана миграции.
- Не создавать tag до прохождения CI, device acceptance и настройки production environment.
- Не заявлять полный SBOM или полный license audit.
- Не считать успешный CI доказательством no-leak или работоспособности всех Tor топологий.
