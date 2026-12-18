# Сборка, подпись и выпуск DROP//OFF Mobile

## 1. Debug CI

Обычная сборка выполняется на Windows 10/11 x64 с JDK 21 и Android SDK Platform API 37.1:

~~~powershell
.\scripts\build-ui.ps1
~~~

Скрипт запускает unit tests, собирает Debug APK и проверяет Arti/Lyrebird native payload. CI workflow \`.github/workflows/android-ci.yml\` выполняется на self-hosted Windows X64 runner TWS. Debug APK и диагностика загружаются как Actions artifacts. Это не production Release и не должны публиковаться как стабильная версия.

## 2. Production signing key

### Модель

Для GitHub sideload distribution используется один постоянный production keystore:
- PKCS12;
- RSA 4096;
- SHA256withRSA;
- срок действия 10 000 дней;
- alias: \`dropoff-release\`;
- отдельная SHA-256 fingerprint проверка сертификата после сборки.

Не генерируйте новый ключ для каждого релиза. Android не позволит установить обновление поверх существующей установки, если сертификат подписи изменится.

Keystore хранится у владельца проекта вне Git и загружается в GitHub Actions Secrets только в base64-виде. Runner декодирует его в \`RUNNER_TEMP\` на время подписания и удаляет в cleanup step. Не помещайте keystore в репозиторий, release assets, Actions artifacts, общий build cache или чат.

### Создание ключа и настройка GitHub Secrets

Требования на машине владельца:
- JDK 21 (\`keytool\`);
- GitHub CLI (\`gh\`);
- авторизация GitHub CLI с правом управления Actions repository secrets.

Выполнить из checkout репозитория:

~~~powershell
gh auth login
.\scripts\setup-release-signing.ps1
~~~

Скрипт:
1. Запрашивает пароль как SecureString (не менее 24 символов).
2. Создаёт \`%USERPROFILE%\DROP-OFF\signing\dropoff-production.p12\`.
3. Экспортирует публичный сертификат DER.
4. Проверяет keystore через keytool.
5. Загружает в repository Actions Secrets:
   - \`DROP_OFF_KEYSTORE_BASE64\`
   - \`DROP_OFF_KEYSTORE_PASSWORD\`
   - \`DROP_OFF_KEY_ALIAS\`
   - \`DROP_OFF_KEY_PASSWORD\`
   - \`DROP_OFF_SIGNING_CERT_SHA256\`

Пароль keystore и private key в текущем bootstrap одинаковый. Это допустимо для PKCS12 и упрощает эксплуатацию. Пароль не выводится в консоль и передаётся keytool через environment variable, а не command-line argument.

**Backup обязателен:** сделать минимум две зашифрованные offline-копии PKCS12 keystore и пароля в раздельных защищённых местах. GitHub Secret не является backup. Проверить восстановление копии до первого публичного релиза. Потеря ключа означает невозможность обновить установленную копию с сохранением package ID и данных.

### GitHub Environment

Перед первым tag:
1. В GitHub Settings → Environments создать environment \`production\`.
2. Включить required reviewers (владелец проекта).
3. Запретить deployment из незащищённых веток; release job запускается только по version tag.
4. Убедиться, что secrets добавлены как repository secrets и доступны этому environment (или перенести их в environment secrets).
5. Защитить tag pattern \`v*\` от force-update и удаления через tag ruleset.

Подключённый GitHub API integration не предоставляет управление environment secrets/protection rules, поэтому эти настройки выполняются владельцем в GitHub UI. Release workflow уже указывает \`environment: production\` и не должен запускаться до ручной настройки approval gate.

## 3. Release build

Локальный проверочный запуск после настройки signing environment:

~~~powershell
.\scripts\release.ps1
~~~

Скрипт:
- требует все четыре signing variables;
- требует существующий keystore;
- запускает unit tests;
- проверяет JUnit XML results;
- выполняет \`:app:verifyReleaseApkNativeIntegrity\` (включает \`assembleRelease\`);
- проверяет подпись через \`apksigner verify --verbose --print-certs\`;
- создаёт SHA-256 sidecar.

Gradle Release packaging fail-closed: без signing secrets или файла keystore задача Release должна завершиться ошибкой. Debug CI не требует production credentials.

## 4. Tag-driven publication

Workflow: \`.github/workflows/android-release.yml\`.

Формат tag строго равен \`v<versionName>\` из \`app/build.gradle.kts\`. Для текущего кандидата это будет:

~~~text
v0.4.0-p4.3.0-runtime-recovery
~~~

Это пример ожидаемого формата, не опубликованный tag и не разрешение на выпуск.

Workflow:
1. Запускается только на push tag \`v*\`.
2. Использует protected GitHub environment \`production\`.
3. Проверяет, что tag указывает точно на текущий \`main\` commit и совпадает с \`versionName\`.
4. Проверяет JDK/Android SDK.
5. Декодирует keystore в \`RUNNER_TEMP\`.
6. Генерирует Gradle CycloneDX SBOM.
7. Выполняет fail-closed license readiness gate.
8. Готовит Xray-core source archive с pinned MPL-2.0 commit и notices bundle.
9. Собирает Release APK, проверяет native payload, подпись и certificate fingerprint.
10. Создаёт draft GitHub Release, загружает APK/source/SBOM/notices/checksums и только после успешной загрузки публикует Release.
11. Удаляет временный keystore.

Workflow не создаёт tag автоматически. Tag должен быть создан владельцем после merge проверенной ветки в \`main\`, прохождения release gates и подтверждения backup signing key. До выполнения этих условий tag не публиковать.

## 5. SBOM и лицензии

Gradle CycloneDX plugin генерирует resolved dependency SBOM:

~~~powershell
.\gradlew.bat :app:cyclonedxDirectBom --console=plain
~~~

Ожидаемый файл: \`app/build/reports/cyclonedx-direct/bom.json\`.

Нативные компоненты не являются Gradle dependencies. Скрипты native build теперь сохраняют исходные dependency graphs в `.build/native/`: Arti — `arti-cargo-metadata.json`, Lyrebird — `lyrebird-go-modules.jsonstream` и `lyrebird-go-module-graph.txt`. Для них требуется отдельный resolved inventory:
- Arti 2.9.0: Cargo/Rust dependency graph с фактическими features;
- Lyrebird 0.10.1: Go module graph;
- libXray AAR: содержимое AAR, native libraries и embedded notices;
- Xray-core v26.11.9: MPL-2.0 source at pinned commit \`676eaf66f8f05d4d558ee7a74b4736623d3feeb9\`.

\`licenses/SBOM/native-direct-components.cdx.json\` — только direct-component inventory. Он не является полным native SBOM.

Release gate \`scripts/verify-release-license-bundle.ps1\` требует:
- Gradle CycloneDX SBOM с license metadata для каждого resolved component;
- native transitive CycloneDX SBOM;
- native license review с нулём unknown/unapproved licenses;
- upstream license texts Arti и Lyrebird;
- Xray-core exact source pin;
- заполненное human approval file \`licenses/RELEASE_APPROVED.md\`.

До появления этих проверенных материалов workflow намеренно не публикует APK. Release integrity task дополнительно проверяет, что first-party Apache-2.0, libXray MIT, Xray-core MPL-2.0 и third-party notices assets реально находятся внутри APK. В приложении есть экран «Открытые лицензии», но список текстов пока неполон до завершения Arti/Lyrebird inventory.

## 6. Release assets

После успешного выпуска GitHub Release должен содержать:
- \`dropoff-mobile-release.apk\`;
- SHA-256 sidecar и \`SHA256SUMS.txt\`;
- \`BUILD-MANIFEST.txt\` с source commit, tag, runner и signer fingerprint;
- source archive DROP//OFF;
- Gradle runtime SBOM и native transitive SBOM;
- \`THIRD_PARTY_NOTICES.md\` и open-source notices bundle;
- исходники Xray-core exact pinned commit под MPL-2.0.

Release notes должны прямо указывать ссылку на соответствующий Xray-core source archive и лицензии.

## 7. Запреты

- Не публиковать Debug APK как production.
- Не коммитить keystore, passwords, private keys или signing properties.
- Не подписывать разные релизы разными ключами без плана миграции.
- Не создавать tag до прохождения license gate и device acceptance.
- Не считать наличие LICENSE в репозитории подтверждением готовности binary redistribution.
- Не считать успешный CI доказательством no-leak или работоспособности всех Tor топологий.
