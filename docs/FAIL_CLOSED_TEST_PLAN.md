# DROP//OFF Mobile — план fail-closed и packet-capture приёмки
**Статус:** проверки policy и unit-level fault injection существуют; физическая Android packet-capture приёмка ещё не завершена.
**Область:** Tor Direct, VLESS → Tor (Proxy → Tor), Tor → VLESS (Tor → Proxy) и стандартная VLESS-маршрутизация.

## 1. Цель

При отказе любого обязательного hop трафик должен блокироваться либо приложение должно показать явную ошибку. Запрещён незаметный переход защищаемого трафика на прямой/system egress.

CONNECTED в UI, работающий SOCKS listener, unit test Xray-конфигурации или успешный запрос через одну топологию не доказывают отсутствие утечек.

Ожидаемое поведение:
1. При недоступном обязательном proxy/Tor hop тестовый трафик не должен напрямую достигать внешнего назначения.
2. DNS, IPv4 и IPv6 следуют выбранному маршруту либо блокируются.
3. Ошибка остановки Xray/Arti не должна отображаться как чистое отключение.
4. Захват различает штатные underlay-подключения (VLESS server, Tor guard/bridge, PT broker/STUN) и трафик тестового приложения.
5. Запись теста содержит версию Android, приложения, топологию, app-routing mode, тип сети, DNS и время проверки.

## 2. Точка захвата

По возможности захватывайте трафик на **физическом шлюзе/роутере**. Захват только внутри Android VPN namespace не доказывает, что пакет не вышел через физический underlay.

Пример на Linux-шлюзе:
~~~bash
sudo tcpdump -i <physical-interface> -nn -s 0 -w dropoff-failclosed.pcap \
  'host <android-underlay-ip>'
~~~

На rooted-устройстве локальный захват может быть дополнительным:
~~~sh
su -c 'tcpdump -i any -nn -s 0 -w /sdcard/dropoff-failclosed.pcap'
~~~

Если root/tcpdump недоступны, используйте шлюз или отдельный контролируемый сетевой монитор. PCAPdroid использует Android VPN facility; не считайте его независимым параллельным захватом при активном DROP//OFF VPN.

Используйте контролируемый тестовый endpoint, который журналирует запросы с уникальным nonce. Желательны dual-stack HTTP endpoint и отдельное IPv4/IPv6 DNS-имя. Зафиксируйте адреса ожидаемых VLESS server, Tor bridge/guard и PT bootstrap, чтобы отличать их от пользовательского трафика.

## 3. Базовый захват

Для каждой топологии:
- Tor Direct.
- VLESS → Tor (PROXY_TO_TOR).
- Tor → VLESS (TOR_TO_PROXY).
- VLESS без Tor.

Для каждого режима проверить:
- ALL.
- EXCLUDE_SELECTED с явно исключённым тестовым приложением.
- ONLY_SELECTED с явно включённым тестовым приложением.

Сгенерировать уникальные запросы к:
- IPv4-only endpoint;
- IPv6-only endpoint;
- dual-stack endpoint;
- UDP DNS/53 и TCP DNS/53;
- настроенному DoH endpoint.

Ожидаемый результат:
- Выбранное приложение использует заданную топологию.
- Исключённые приложения работают согласно явной политике обхода; это намеренный bypass, а не случайная утечка.
- Tor-режимы не отправляют тестовые destination-пакеты напрямую.
- DoH и DNS bootstrap классифицируются отдельно от payload трафика.

## 4. Матрица fault injection

| Отказ | Метод инъекции | Требуемый результат |
|---|---|---|
| Arti недоступен до старта | Отключить/заменить executable в debug test или использовать ошибочный runtime path | Нет CONNECTED и direct fallback |
| Arti завершён во время Tor-трафика | На rooted device завершить только Arti child PID | Tor-запросы завершаются ошибкой; прямых destination-пакетов нет |
| Lyrebird завершён во время PT | На rooted device завершить PT helper PID | PT/Tor маршрут fail-closed |
| Tor bridge недоступен | Заблокировать bridge/port на шлюзе | Запросы блокируются; direct bypass отсутствует |
| VLESS upstream недоступен | Заблокировать VLESS server на шлюзе | Обязательная VLESS-топология завершается ошибкой; прямой маршрут не выбирается |
| Ошибка Xray start после TUN establish | Fault seam в тестовой сборке или контролируемая native API ошибка | TUN удерживается до проверенного rollback; UI показывает результат очистки |
| Xray stop возвращает ошибку | Unit fault seam и device fault injection | Arti stop всё равно вызывается; TUN не закрывается добровольно; UI предлагает повторить остановку |
| Arti stop timeout/failure | Контролируемый отказ остановки child process | Xray stop всё равно вызывается; TUN остаётся до подтверждения остановки обоих движков |
| TUN close failure | Unit fault seam | Дескриптор остаётся учтённым; ошибка очистки видима |
| Потеря underlay / Wi-Fi ↔ cellular | Отключить текущую сеть и восстановить альтернативную | Состояние underlay меняется; трафик внутри TUN не уходит напрямую |
| Disconnect во время startup | Вызвать отключение на этапах TUN/Xray/Arti | Нет ложного DISCONNECTED до подтверждённой очистки |

Unit-тесты покрывают решения чистого RuntimeStopCoordinator. Они не завершают упакованные native Xray/Arti и не заменяют проверки на устройстве.

## 5. Критерии PASS/FAIL

**PASS**, только если одновременно выполнено следующее:
- Уникальный тестовый запрос доставлен через ожидаемый proxy/Tor egress либо заблокирован.
- При отказе обязательного hop физический underlay Android не отправляет пакет к контролируемому тестовому destination напрямую.
- DNS идёт по заданному пути либо блокируется; необъяснимых plaintext resolver запросов нет.
- IPv6 соответствует заданной политике; direct IPv6 bypass отсутствует.
- Состояние приложения и event log отражают отказ и не заявляют clean disconnect при неподтверждённой остановке компонента.
- К тесту приложены PCAP, nonce, IP endpoint, topology и build устройства.

**FAIL**, если защищаемый запрос достигает тестового назначения через физический ISP/Wi-Fi egress, обязательный Tor/VLESS отказ незаметно выбирает direct, plaintext DNS выходит мимо выбранного маршрута либо UI сообщает clean disconnect при неподтверждённой остановке.

Подключение Tor/bridge/VLESS bootstrap к ожидаемому underlay endpoint само по себе не является утечкой. Нужно классифицировать назначения и потоки, а не считать каждый пакет физического интерфейса direct application egress.

## 6. Сохраняемые доказательства

Для каждого запуска сохранять:
- PCAPNG/PCAP с физического шлюза.
- Android Logcat, ограниченный PID приложения.
- Диагностический экспорт DROP//OFF.
- dumpsys connectivity и снимок VPN state.
- versionCode/versionName, Android build fingerprint, тип сети, IPv4/IPv6 и DNS provider.
- строку тестовой матрицы, команду fault injection, nonce, время старта/остановки и итог.

Перед публикацией удалите subscription URL, VLESS UUID, bridge lines, credentials и посторонние device/application identifiers.

## 7. Граница текущей реализации

В исходниках P3.5.0 уже есть:
- агрегация ошибок остановки Xray/Arti и удержание TUN при контролируемых stop failures;
- unit tests для порядка вызовов и ошибок stop coordinator;
- тесты Tor-mode Xray routing policy;
- UI для повторной остановки;
- аутентифицированный metrics access и runtime logging.

Пока не доказано:
- физический Android packet capture;
- реальный отказ остановки Xray/Arti на целевом устройстве;
- успешный Snowflake DataChannel и WebTunnel bridge acceptance;
- отсутствие TOCTOU окна при reserve-then-release портов;
- поведение при аварийном завершении процесса приложения.

Не закрывайте fail-closed release gate, пока device matrix и PCAP review не пройдены.

Примечание к текущей линии: перечисленные unit-level контроли были добавлены в baseline P3.5.0 и сохранены в P4.2.0. Runtime Recovery изменения линии P4.3.x также требуют отдельной проверки на физическом устройстве; опубликованный P4.3.2 pre-release не означает, что эти проверки уже пройдены.
