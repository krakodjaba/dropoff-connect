# Журналы runtime и Android Logcat
**Хранение:** только app-private storage Android.
**Сетевой экспорт:** приложение само ничего не загружает; экспорт запускается пользователем через Android share sheet.
## 1. Источники журналов
Экран **Ещё → Логи и Logcat** объединяет три разных источника:
| Источник | Расположение / метод | Область и ограничения |
|---|---|---|
| Журнал приложения DROP//OFF | filesDir/logs/dropoff-runtime.log | События приложения и lifecycle VPN Service; app-private файл |
| Журнал Arti | noBackupFilesDir/arti/arti.log | Вывод дочернего процесса Arti; показываются последние 512 KiB и не более 400 строк |
| Android Logcat | /system/bin/logcat -d --pid=<app PID> -t 400 | Best-effort журнал текущего процесса; Android может ограничить доступ |
Приложение не запрашивает android.permission.READ_LOGS, не пытается читать журналы других приложений и не заявляет, что встроенный экран является системным Logcat viewer.
Журнал приложения ротируется при достижении 512 KiB и хранит два предыдущих файла. UI показывает не более 400 объединённых строк. Arti log reader ограничивает чтение последними 512 KiB до декодирования текста. Logcat ограничен 400 строками и 256 KiB.
Сообщения Xray/libXray могут появляться в Android Logcat в зависимости от пути логирования AAR/runtime. Приложение не перехватывает каждый native log stream; app event file не является полной трассировкой всех процессов.
## 2. Redaction и приватность
Перед записью application events текущий redactor удаляет распространённые proxy/subscription URL schemes и значения полей token, password, UUID, short ID, private key и authorization. Arti log tail и Logcat текущего процесса проходят через тот же best-effort redactor перед показом и экспортом.
Redaction не является формальной гарантией информационных потоков. Неизвестные имена ключей, немаркированные секреты, IP-адреса, bridge metadata, домены, время, объём трафика и произвольные native payload могут остаться. Не считайте экспорт анонимным или безопасным для публичной публикации без ручной проверки.
Subscription URL, полный импортированный Xray config и per-session SOCKS password не должны намеренно добавляться в diagnostic event. Session credentials остаются временными и не записываются в persistent configuration. LocalProxyCredentials.toString() скрывает credentials.
## 3. Операции UI
- **Обновить** читает app log, Arti log tail и Logcat текущего процесса.
- **Экспорт** формирует диагностический текстовый отчёт и открывает Android share sheet. Экспорт — действие пользователя; приложение не загружает отчёт на сервер DROP//OFF.
- **Очистить app log** удаляет только три файла журналов приложения DROP//OFF. Arti log и Android Logcat buffers не очищаются.
- **Panic Wipe** удаляет app-private files, cache и noBackupFilesDir, включая application и Arti logs, после проверенной остановки runtime. Это логическое удаление sandbox-данных, а не forensic overwrite flash.
## 4. Резервный сбор через ADB
Если Android запрещает встроенный Logcat, используйте доверенную рабочую станцию с включённой USB debugging:
~~~powershell
adb shell pidof digital.dropoff.mobile
adb logcat --pid=<PID> -v threadtime
~~~
Ограниченный захват в файл:
~~~powershell
$pid = (adb shell pidof digital.dropoff.mobile).Trim()
if (-not $pid) { throw "DROP//OFF process is not running." }
adb logcat --pid=$pid -d -t 2000 -v threadtime |
    Set-Content -Encoding UTF8 .\dropoff-logcat.txt
~~~
ADB Logcat может содержать данные, которых нет во встроенном redacted viewer. Перед передачей проверьте URL, identifiers, bridge lines, endpoints и credentials.
## 5. Чек-лист приёмки
- [ ] App log создаётся в app-private filesDir.
- [ ] Ротация сохраняет не более активного файла и двух резервных.
- [ ] Чтение Arti logs не загружает неограниченный файл в память.
- [ ] Logcat viewer показывает отказ доступа/пустой результат, а не заявляет системный охват.
- [ ] Тесты URL и common secret-field redaction проходят.
- [ ] Экспорт не содержит raw subscription URL и session SOCKS credentials на контролируемых fixtures.
- [ ] Panic Wipe удаляет журналы после успешной очистки runtime.
- [ ] Device test подтверждает полезные логи connect, disconnect, Xray/Arti startup errors и PT failures.
