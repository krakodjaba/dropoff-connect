# Windows self-hosted runner

## Назначение

Сборка DROP//OFF Mobile выполняется на существующем self-hosted runner **TWS / Windows / X64**. Workflow не содержит GitHub-hosted fallback: job не должен неожиданно переезжать на windows-latest или Linux.

## Toolchain

Runner должен иметь:
- JDK 21;
- Android SDK Platform API 37.1;
- Android SDK Platform Tools (adb.exe);
- доступ к PowerShell 5.1+ и Gradle Wrapper.

Рекомендуется запускать runner service от того же Windows-пользователя, у которого установлены JDK и Android SDK. При другом service account пути LOCALAPPDATA и права доступа будут отличаться.

## Workflow

Файл: .github/workflows/android-ci.yml.

На push в main, pull request в main, push tag v* и ручной workflow dispatch выполняются:
1. Проверка toolchain.
2. Проверка синтаксиса scripts/build-ui.ps1.
3. scripts/build-ui.ps1: unit tests, Debug APK, native integrity.
4. Сохранение build outputs в %USERPROFILE%\dropoff-mobile-builds\<run>-<attempt>.
5. Best-effort сбор device diagnostics.
6. Загрузка build artifact и диагностического artifact с разными сроками хранения.

GitHub-hosted minutes не расходуются на исполнение self-hosted job. Artifact storage/retention и GitHub Actions usage всё равно должны учитываться в настройках репозитория.

## ADB target

Workflow не должен содержать фиксированный Wi-Fi IP или порт Android-устройства. Скрипт scripts/collect-device-logs.ps1:
- использует DROP_OFF_ADB_DEVICE, если переменная задана;
- иначе выбирает единственное уже подключённое ADB-устройство;
- пропускает сбор логов, если устройств нет или подключено несколько.

Для ручного выбора:

~~~powershell
$env:DROP_OFF_ADB_DEVICE = "serial-or-ip:port"
.\scripts\collect-device-logs.ps1
~~~

Сбор диагностики best-effort и не должен ломать успешную сборку APK при недоступном устройстве.

## Безопасность runner

- Не исполняйте недоверенный PR-код на runner с доступом к личным файлам, production keystore или токенам.
- Используйте минимально привилегированную Windows-учётную запись.
- Не храните keystore и пароли в репозитории или логах.
- Не добавляйте GitHub-hosted fallback без явного решения владельца проекта.
- Перед включением release workflow проверьте permissions и signing pipeline.

## Защита от недоверенных PR

Job пропускает pull request, если head repository отличается от основного репозитория. Это обязательная защита: внешний PR может содержать произвольный Gradle/PowerShell код и получить доступ к файлам и окружению self-hosted runner. После review сопровождающий может перенести изменения в доверенную внутреннюю ветку для CI. Не заменяйте pull_request на pull_request_target и не запускайте непроверенный fork-код на TWS.

## Установка последней локальной сборки

CI сохраняет APK по точному шаблону:

%USERPROFILE%\dropoff-mobile-builds\<run-number>-<run-attempt>\app-debug.apk

Для установки последней локально сохранённой сборки используйте:

~~~powershell
.\scripts\install-latest-runner-apk.ps1
~~~

Скрипт:
- читает только каталог %USERPROFILE%\dropoff-mobile-builds, который задан workflow;
- выбирает максимальный номер run/attempt с готовыми APK и BUILD-MANIFEST;
- сверяет APK SHA-256 с SHA256SUMS.txt;
- использует Android SDK Platform Tools из ANDROID_HOME / ANDROID_SDK_ROOT / стандартного LOCALAPPDATA;
- выбирает единственное авторизованное устройство либо запрашивает выбор при нескольких;
- устанавливает через adb install -r, сохраняя данные приложения.

Если runner service работает под отдельной учётной записью, задайте явный путь к её каталогу сборок параметром -BuildRoot. Для выбора устройства используйте -Device SERIAL. Скрипт не ищет файлы по всему диску и не загружает произвольные Actions ZIP.
