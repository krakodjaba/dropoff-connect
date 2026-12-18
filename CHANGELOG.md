# История изменений

## 0.4.0-p4.3.0-runtime-recovery — кандидат

CI run #50312136902 на self-hosted TWS — SUCCESS. Debug APK собран, подпись v2 проверена, native integrity пройдена. Физический device acceptance и packet capture ещё не выполнены; это не production-релиз.

- Исправлена модель импорта share-ссылок: отдельный локальный профиль вместо очистки списка подписок.
- Добавлено объединение узлов, дедупликация одинаковых outbound и разрешение конфликтов tag.
- Новая HTTPS-подписка больше не должна переключать активный профиль без необходимости.
- Старые standalone nodes мигрируют в локальную группу при добавлении подписки.
- Успешный rollback после ошибки старта публикует DISCONNECTED, чтобы разрешить повторную проверку и подключение.
- Добавлен аварийный runtime reset по удержанию основной кнопки 5 секунд.
- Убран жёстко заданный ADB IP/порт из CI diagnostics; target определяется динамически или через DROP_OFF_ADB_DEVICE.
- Автоматическая публикация Debug APK в GitHub Releases отключена до настройки production signing.
- Исправлено извлечение endpoint для Hysteria2/Hysteria outbound из массива settings.servers; добавлены unit tests для обоих вариантов.

## 0.4.0-p4.2.0-ui-polish

- Полировка типографики, действий и popup controls.
- Темы Light/Dark и accent presets.
- Per-node Fingerprint / Fragment / Mux и улучшенная видимость Observatory recovery.
- Более понятные настройки и routing editor.

## 0.4.0-p4.1.0-smart-friendly

- Контекстные параметры соединения на карточке узла.
- Поиск узлов и progressive disclosure настроек.
- Более ясные состояния Observatory и Smart Select.

## 0.4.0-p4.0.0-connection-recovery

- Адаптивное восстановление параметров TLS/REALITY.
- Улучшенные connection cards и per-node diagnostics.
- Расширенные Xray routing matchers и visual rule builder.
