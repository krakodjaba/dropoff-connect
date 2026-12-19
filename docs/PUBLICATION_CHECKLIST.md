# Чек-лист готовности к публикации

Чек-лист разделяет готовность репозитория/CI и разрешение на распространение production APK.

## Репозиторий и инженерная инфраструктура

- [x] Публичный репозиторий krakodjaba/dropoff-connect использует main как default branch.
- [x] README, architecture, contribution и security documentation присутствуют.
- [x] Apache-2.0 указан для допустимых first-party файлов; границы сторонних лицензий описаны.
- [x] CI на push в main запускается на выделенном Windows x64 runner.
- [x] PR validation работает на GitHub-hosted Ubuntu, а не на постоянном maintainer runner.
- [x] Main CI проверяет unit tests, Debug APK и native payload integrity.
- [x] Последний проверенный main CI зелёный: [#50527304454](https://github.com/krakodjaba/dropoff-connect/actions/runs/50527304454).
- [x] PR release-tooling validation зелёный: [#50526266367](https://github.com/krakodjaba/dropoff-connect/actions/runs/50526266367).
- [x] Активный tag ruleset защищает refs/tags/v* от удаления, обновления и non-fast-forward изменений.
- [x] Tag-triggered production release workflow присутствует.
- [ ] Настроить/проверить branch protection и required status checks для main; connector не может прочитать endpoint branch protection.
- [ ] Подтвердить production environment restrictions и доступность всех пяти signing secrets в repository Settings.

## Подпись и release pipeline

- [x] Gradle Release packaging fail-closed без production signing credentials.
- [x] Production PKCS12 signing bootstrap script существует.
- [x] Release workflow материализует keystore во временном каталоге runner и удаляет его после job.
- [x] Release workflow проверяет APK signature и закрепляет signer certificate SHA-256.
- [x] Release workflow проверяет tag protection, точный main commit и versionName.
- [x] Release workflow подготавливает APK, checksums, manifest, source archive и notices/source-delivery material.
- [ ] Подтвердить две зашифрованные offline backup-копии постоянного keystore и его пароля.
- [ ] Выполнить первый production-signed Release build и сверить signer fingerprint.
- [ ] Установить production-signed APK и проверить in-place update поверх предыдущей установки.
- [ ] Подготовить и утвердить changelog/release notes первого публичного APK.

Не запускай signing bootstrap повторно в новом каталоге, если постоянная signing identity уже существует. Новый ключ будет другой Android signing identity.

## Device и network acceptance

- [ ] Установка на физическое Android-устройство и проверка fresh install.
- [ ] Проверка обновления без очистки app data.
- [ ] VLESS/Hysteria2 без Tor.
- [ ] Tor Direct.
- [ ] Proxy → Tor.
- [ ] Tor → Proxy.
- [ ] Vanilla Bridge, obfs4, Snowflake и WebTunnel.
- [ ] IPv4/IPv6 и DNS.
- [ ] Wi-Fi/cellular handover и потеря underlay.
- [ ] Fail-closed при сбоях Arti/Lyrebird/Xray/TUN.
- [ ] Gateway packet capture для критических топологий.
- [ ] Проверка экспортированных логов и diagnostics на утечки секретов.
- [ ] Privacy notice на основе наблюдаемого поведения.

## Лицензии и source delivery

- [x] Корневой LICENSE и известные third-party notices сохранены.
- [x] Подготовка pinned Xray-core source archive входит в release workflow.
- [x] SBOM generation и transitive license-inventory gates удалены из default CI/release.
- [x] Документация не заявляет полный SBOM или полный license audit.
- [ ] Повторно проверить применимые license notices и pinned Xray-core source commit при обновлении bundled runtime components.

## Решение о релизе

Зелёного CI недостаточно для публикации APK. Production publication остаётся заблокирована до device acceptance, gateway packet capture, проверки подписи, offline backup ключа и privacy review.
