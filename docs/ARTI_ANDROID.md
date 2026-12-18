# Arti и Tor Pluggable Transports — Android ARM64

## Локальная архитектура

DROP//OFF остаётся единственным владельцем Android VPN. Arti и Lyrebird — дочерние исполняемые файлы, которыми управляет существующий Kotlin runtime и VpnService; Xray/libXray остаётся proxy engine. Серверный helper, WARP, второй Android VPN и специальная конфигурация VLESS-сервера не требуются.

~~~text
Android VpnService (DROP//OFF)
  ├─ Xray / libXray
  │    ├─ пользовательские VLESS/subscription узлы
  │    └─ локальный аутентифицированный SOCKS inbound для Proxy → Tor
  └─ Arti 2.9.0 (SOCKS 127.0.0.1)
       └─ Lyrebird 0.10.1 (managed PT executable)
            ├─ obfs4
            ├─ Snowflake
            └─ WebTunnel
~~~

Arti собран с feature pt-client. Arti не поставляет PT helper-программы самостоятельно; выбранный managed transport запускается отдельным процессом. Lyrebird предоставляет три поддерживаемых протокола в одном ARM64 executable. Используется интерфейс Tor managed transports, без добавления второй Go-библиотеки внутрь процесса libXray.

## Поддерживаемые топологии

- **Vanilla Bridge → Tor → VLESS:** существующий Arti bridge mode и выбранный Xray route.
- **obfs4 → Tor → VLESS:** Arti запускает Lyrebird для obfs4; bridge line должна содержать cert и iat mode.
- **Snowflake → Tor → VLESS:** Arti запускает Lyrebird Snowflake; встроены стандартные Tor Project bridge lines, также допускаются пользовательские.
- **WebTunnel → Tor → VLESS:** Arti запускает Lyrebird WebTunnel; требуется WebTunnel bridge line.
- **VLESS → Tor (Proxy → Tor):** Xray запускается до Arti. Arti получает аутентифицированный временный loopback SOCKS underlay через Xray. При выборе PT Arti 2.9 передаёт channel.outbound_proxy в managed PT manager, который выставляет TOR_PT_PROXY для Lyrebird. В Vanilla Bridge/Direct используется тот же process-local channel.outbound_proxy override.
- **Tor → VLESS (Tor → Proxy):** первый proxy outbound Xray направляется через Arti SOCKS с помощью streamSettings.sockopt.dialerProxy. Сам Arti bootstrap использует device underlay или настроенный Tor bridge.

Это клиентские топологии. Удалённые endpoints — обычные bridge infrastructure или обычные VLESS-серверы пользователя. Изменять сервер или устанавливать дополнительные серверные процессы не требуется.

## Сборка native ARM64 на Windows

Требования для пересборки native executables: Windows 10/11, Git, Android NDK 28+, Rust stable + Cargo, JDK 21, Android SDK и интернет для первой загрузки toolchain/source. build-pt-android.ps1 скачивает Go 1.27.3 с go.dev и проверяет опубликованный SHA-256 до распаковки.

~~~powershell
$env:ANDROID_NDK_HOME = "$env:LOCALAPPDATA\Android\Sdk\ndk\<installed-version>"
.\scripts\build-arti-android.ps1
.\scripts\build-pt-android.ps1
~~~

Обычная сборка:

~~~powershell
.\scripts\build-ui.ps1
~~~

Для принудительной пересборки native runtime:

~~~powershell
.\scripts\build-ui.ps1 -RebuildNative
~~~

Результаты:

- app/src/main/jniLibs/arm64-v8a/libarti.so
- app/src/main/jniLibs/arm64-v8a/liblyrebird.so

Оба файла должны быть Android ELF64/AArch64 PIE executables с interpreter /system/bin/linker64 и совместимым ELF LOAD alignment. Build scripts проверяют эти свойства. Gradle сохраняет executable bytes и извлекает native libraries в nativeLibraryDir.

## Конфигурация managed PT

Сгенерированный Arti TOML содержит одну managed transport entry:

~~~toml
[[bridges.transports]]
protocols = ["obfs4", "snowflake", "webtunnel"]
path = "/data/app/.../liblyrebird.so"
arguments = []
run_on_startup = false
~~~

Активируется только протокол, указанный в выбранной bridge line. Lyrebird запускается Arti и наследует PT environment, сформированное Arti. В Proxy → Tor настройка Arti channel.outbound_proxy передаётся PT manager в Lyrebird как TOR_PT_PROXY; credentials существуют только в процессе/временной сессии и не записываются в arti.toml.

## Обработка bridge lines

- Vanilla Bridge: IP literal endpoint, fingerprint, без PT arguments.
- obfs4: endpoint, fingerprint, cert= и iat-mode=0|1.
- Snowflake: встроенные стандартные Tor Project lines или пользовательские Snowflake bridge lines.
- WebTunnel: DNS hostname или IP endpoint, HTTPS url= и поддерживаемая ver=0.0.1.
- Ввод ограничен 8 192 символами и 32 строками; дублирующиеся/неизвестные параметры, неверные fingerprints и не-HTTPS URLs отклоняются.
- Получение obfs4/WebTunnel bridge lines сейчас запускается вручную через официальную Tor BridgeDB ссылку в UI. Автоматическое получение/обновление не реализовано.

Snowflake defaults закреплены по обновлению Tor Project config от 2026-04-14. Это конфигурационные данные, а не гарантия доступности или актуальности. В дальнейшем их нужно обновлять по официальному источнику Tor Project.

## Runtime и границы защиты от утечек

- Пакет DROP//OFF исключён из TUN routing, чтобы Arti/Lyrebird/Xray могли выходить в underlay без route loop.
- В Proxy → Tor Xray запускается до Arti; VPN не объявляется CONNECTED, пока Arti SOCKS endpoint не проходит TCP CONNECT check.
- Если выбранный PT helper отсутствует или некорректен, startup завершается ошибкой вместо fallback на direct Tor.
- Service управляет порядком остановки и завершает Arti перед очисткой runtime state. Arti управляет lifecycle managed PT child.
- Чувствительное логирование отключено; bridge lines не включаются в экспортируемую диагностику.
- SOCKS TCP CONNECT check подтверждает доступность одного TCP destination, а не независимо измеренный публичный exit IP. UDP, DNS, IPv6, network handover, PT bridge reachability и отсутствие утечек требуют device tests и packet capture.

## Граница текущей валидации

Static source checks и JVM unit tests покрывают parsing, config generation и routing invariants. Они не доказывают, что PT binaries действительно проходят bootstrap через bridge у конкретного оператора связи. Перед приёмкой нужны Android build и проверки на физическом устройстве по плану docs/P3_4_TOR_TRANSPORTS.md.

## Native executable packaging requirement

Arti (`libarti.so`) and Lyrebird (`liblyrebird.so`) are Android ARM64 PIE executables launched with `ProcessBuilder` from `ApplicationInfo.nativeLibraryDir`; they are not merely libraries loaded through JNI. Keep Android native-library extraction enabled: the manifest retains `android:extractNativeLibs="true"`, and Gradle uses `jniLibs.useLegacyPackaging = true`. Removing either packaging guarantee can leave the executable unavailable as a filesystem path or without the expected executable permissions. CI verifies the packaged ELF payload, but physical-device launch remains part of acceptance testing.
