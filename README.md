# chrome-max / max-browser

Запуск браузера в изолированном сетевом окружении: трафик идёт **только** через физический интерфейс (`wlan0`/`wwan0`/`wan0`/`lan0`) в обход `tun`/`wg`/`awg` и других VPN-интерфейсов. Окружение поднимается при старте и уничтожается после закрытия последнего окна.

В репозитории два независимых лаунчера:

| Файл | Платформа | Изоляция |
|------|-----------|----------|
| `max-browser` | Linux (bash) | Полная: отдельный `netns`, policy-routing, firewall |
| `max-browser.ps1` | Windows (PowerShell) | Firewall per-app (блок на VPN-адаптерах) + host-routes к гос-доменам |

Оба скрипта находят установленные гос-приложения РФ (MAX, Госуслуги, RuStore, МойОфис, Сферум и т.п.) и через базовый TUI дают выбрать браузер и приложения, которые нужно гонять мимо VPN. Браузеры определяются автоматически по `.desktop`/реестру/PATH; поддерживаются Chromium-семейство и Firefox-семейство.

---

## Linux: `max-browser`

При запуске скрипт определяет ОС (`uname -s`) и Linux-дистрибутив (`/etc/os-release`, fallback: `lsb_release`/`/etc/debian_version`/`/etc/redhat-release`) и печатает это в лог/`--list`. 

- **Linux**: полная изоляция через `netns` + policy routing + `iptables` (как ниже).
- **macOS**: best-effort обход VPN для гос-доменов через host-routes (`route add -host ... <gateway>` на физическом интерфейсе) + запуск браузера с отдельным профилем; при выходе маршруты удаляются. Это не полный per-app netns-аналог (в macOS другой сетевой стек), но даёт отдельный путь для целевых доменов.

### Как это работает

- Создаётся сетевой namespace `maxnet` c парой `veth` и адресами `10.200.0.0/24`.
- Для подсети заводится отдельная таблица маршрутизации (`51821`), привязанная к физическому WAN, с правилом `ip rule` приоритета `5`.
- Трафик `masquerade`-ится через WAN, а `FORWARD` закрыт по принципу **fail closed**: разрешены только физические интерфейсы из списка, всё остальное `REJECT`.
- При обнаружении активного zapret/zapret2 трафик namespace помечается `DESYNC_MARK` (из конфигурации zapret или `0x40000000` по умолчанию), чтобы NFQUEUE-правила пропускали его. Исключения удаляются при очистке namespace.
- Память браузера ограничена **1 ГБ** (`systemd-run --scope`), swap запрещён.
- Найденные гос-приложения РФ запускаются в том же `netns` — их трафик тоже идёт мимо VPN.
- После закрытия последнего окна (или по `--kill`) namespace и правила удаляются.

### Требования

- `root` (запуск через `sudo`)
- `iproute2`, `iptables`, `systemd`, `runuser`
- `curl` (опционально, для поиска вкладок через DevTools)
- `sqlite3` (опционально, для поиска по истории браузера)
- Установленный браузер: Chrome, Chromium, Edge, Brave, Vivaldi, Opera, Yandex, Firefox, LibreWolf, Waterfox и др.

### Использование

```bash
# Открыть браузер с постоянным профилем (~/.config/chrome-max)
sudo ./max-browser

# Одноразовый профиль (удаляется после закрытия)
sudo ./max-browser --ephemeral

# Найти открытую вкладку в основном Chrome по подстроке URL
# порядок поиска: DevTools :9222 -> файлы сессий -> History
sudo ./max-browser --tab max.ru

# Открыть конкретный адрес
sudo ./max-browser --url https://web.max.ru/

# Прибить изолированный браузер и снести окружение
sudo ./max-browser --kill

# Показать найденные браузеры и гос-приложения (без root)
./max-browser --list

# Открыть страницу со статусами интерфейсов внутри изолированного браузера
sudo ./max-browser --status

# Проверить DNS гос-сервисов и показать сетевую диагностику
./max-browser --check-services
sudo ./max-browser --diagnose

# Сохранить WAN/имя профиля и использовать отдельный профиль
sudo ./max-browser --strategy services --profile-name work --save-config
sudo ./max-browser --recent

# Создать, посмотреть и применить собственную доменную стратегию
./max-browser --create-strategy work --strategy-mode services --domain max.ru --domain web.max.ru --wan wlan0
./max-browser --list-strategies
sudo ./max-browser --strategy work
./max-browser --delete-strategy work

# Подключить исполняемый скрипт стратегии и передать ему документ доменов
chmod +x examples/domain_strategy.py
sudo ./max-browser --strategy-script ./examples/domain_strategy.py --domains-file ./domains.txt --save-config

# Без интерактивного меню (первый браузер, приложения не запускаются)
sudo ./max-browser --no-tui

# Передать аргументы самому браузеру
sudo ./max-browser -- --incognito

# Установить/удалить в /usr/local (можно задать PREFIX)
sudo ./install.sh
sudo ./uninstall.sh
```

Без флагов в интерактивном терминале показывается меню: выбор сети (физического WAN), выбор браузера и выбор гос-приложений РФ для запуска внутри `netns`. В списке сетей перечислены **все** интерфейсы с пояснением: тип (Wi-Fi/Ethernet/VPN/виртуальный), состояние, IPv4 и шлюз; недоступные для bypass помечены причиной (VPN, нет IPv4, нет default-маршрута). Первый пункт — автодетект.

Браузеры ищутся по всем `.desktop` (системным, пользовательским, Flatpak и Snap) и через PATH; в меню показывается движок (`chromium`/`firefox`/`generic`). Профиль передаётся по-разному: Chromium-браузерам — `--user-data-dir`, Firefox-браузерам — `-profile`; для Flatpak/Snap профиль-флаги не добавляются. Если браузер один, меню браузеров пропускается.

### Переменные окружения

| Переменная | Назначение |
|------------|-----------|
| `WAN` | Явно задать физический интерфейс (по умолчанию — автопоиск) |
| `CHROME` | Путь к исполняемому файлу браузера (минуя автопоиск) |

Разрешённые WAN-интерфейсы: `wlan0`, `wwan0`, `wan0`, `lan0`.

### Флаги

| Флаг | Описание |
|------|----------|
| `--ephemeral` | Временный профиль в `/tmp`, удаляется при выходе |
| `--kill` | Завершить изолированный браузер и удалить окружение |
| `--list` | Показать найденные сети, браузеры и гос-приложения и выйти |
| `--status` | Открыть локальную HTML-страницу интерфейсов и маршрутов в изолированном браузере |
| `--diagnose` | Показать маршруты, namespace, VPN-интерфейсы и firewall allowlist |
| `--check-services` | Проверить разрешение DNS для доменов сервисов |
| `--profile-name NAME` | Выбрать постоянный профиль в `~/.config/chrome-max/profiles/` |
| `--strategy strict\|services` | `strict`: весь браузер через физическую сеть; `services`: только домены из списка и DNS, остальное блокируется |
| `--create-strategy NAME` | Создать пользовательскую стратегию; задаётся вместе с `--strategy-mode` и повторяемым `--domain` |
| `--list-strategies` | Показать встроенные и пользовательские стратегии |
| `--delete-strategy NAME` | Удалить пользовательскую стратегию |
| `--strategy-script FILE` | Выполнить пользовательскую стратегию по shebang; скрипт получает файл доменов первым аргументом |
| `--domains-file FILE` | Передать список доменов: по одному домену в строке, строки `#` — комментарии |
| `--save-config` | Сохранить выбранную сеть и имя профиля в `~/.config/chrome-max/config` |
| `--recent` | Показать последние URL, открытые лаунчером |
| `--no-tui` | Без интерактивного меню: первый браузер, приложения не запускаются |
| `--tab ПОДСТРОКА` | Найти вкладку по подстроке URL; фолбэк — `https://web.max.ru/` |
| `--url URL` | Добавить URL для открытия |
| `--` | Всё после — аргументы для браузера |

---

## Windows: `max-browser.ps1`

Прямого аналога `netns` на Windows нет, поэтому изоляция сделана встроенными средствами:

- **Windows Firewall per-app** — для выбранного `.exe` создаются правила, блокирующие исходящий трафик на VPN-адаптерах (WireGuard/OpenVPN/TAP/Wintun/Amnezia/Tailscale/ZeroTier и т.п.).
- **host-routes** — `/32`-маршруты к доменам гос-сервисов (`max.ru`, `gosuslugi.ru`, `esia.gosuslugi.ru`, `rustore.ru`, `myoffice.ru`, `sferum.ru`, …) через физический адаптер с метрикой `1`, чтобы они шли мимо туннеля.
- Браузер запускается с **отдельным профилем** `%LOCALAPPDATA%\Chrome-Max\Profile`.
- Статусная страница отмечает Wintun, tun/tap/wg/awg/amn и другие VPN-адаптеры. Для `winws`/WinDivert она показывает обнаружение: обход требует настройки фильтра zapret на физическом интерфейсе, поскольку `winws` задаёт глобальный WinDivert filter.

Для применения изоляции нужны права **администратора**. Без них скрипт предупредит и запустит только браузер.

### Использование

```powershell
# TUI: выбор сети, браузера и гос-приложений для изоляции
.\max-browser.ps1

# Показать найденное: сети (с пояснением), браузеры, приложения
.\max-browser.ps1 -List

# Выбрать сеть без TUI (подстрочное совпадение имени/описания)
.\max-browser.ps1 -NoTui -Network Wi-Fi

# Указать свой URL
.\max-browser.ps1 -Url "https://example.com"

# Свой путь к профилю
.\max-browser.ps1 -Profile "D:\tmp\chrome-max"

# Одноразовый профиль во %TEMP%
.\max-browser.ps1 -Ephemeral

# Страница состояния интерфейсов внутри изолированного браузера
.\max-browser.ps1 -Status

# Диагностика, проверка DNS и последние URL
.\max-browser.ps1 -Diagnose
.\max-browser.ps1 -CheckServices
.\max-browser.ps1 -Recent

# Именованный профиль и сохранение выбранной сети
.\max-browser.ps1 -ProfileName Work -SaveConfig

# Строго блокировать VPN для браузера или использовать только доменные маршруты
.\max-browser.ps1 -Strategy Strict
.\max-browser.ps1 -Strategy Services

# Создать, применить и удалить собственную стратегию
.\max-browser.ps1 -CreateStrategy Work -StrategyMode Services -Domain @('max.ru','web.max.ru') -Network 'Wi-Fi'
.\max-browser.ps1 -ListStrategies
.\max-browser.ps1 -Strategy Work
.\max-browser.ps1 -DeleteStrategy Work

# Запустить Python-стратегию через интерпретатор и передать документ доменов
.\max-browser.ps1 -StrategyCommand @('python', '.\examples\domain_strategy.py') -DomainsFile .\domains.txt -SaveConfig

# Без TUI: первый браузер, изолировать приложения по подстроке имени
.\max-browser.ps1 -NoTui -Apps MAX,Госуслуги

# Только браузер, ничего не изолировать
.\max-browser.ps1 -NoIsolate

# Удалить созданные правила firewall и маршруты
.\max-browser.ps1 -Remove

# Установить/удалить в профиль текущего пользователя
.\install.ps1 -CurrentUser
.\uninstall.ps1 -CurrentUser
```

Порядок поиска браузера: известные пути → реестр `App Paths` → `PATH`. Кандидаты: Chrome, Edge, Brave, Chromium, Vivaldi, Opera, Yandex, Firefox, Firefox ESR, LibreWolf, Waterfox. Профиль передаётся по движку: `--user-data-dir` для Chromium-семейства, `-profile` для Firefox-семейства.

| Параметр | Описание |
|----------|----------|
| `-Url` | Адрес для открытия (по умолчанию `https://web.max.ru/`) |
| `-Profile` | Каталог профиля браузера |
| `-Ephemeral` | Временный профиль во `%TEMP%` |
| `-List` | Показать сети, браузеры и гос-приложения и выйти |
| `-Status` | Открыть страницу статусов интерфейсов и маршрутов в изолированном браузере; нужны права администратора |
| `-Diagnose` | Показать VPN-адаптеры, default routes и состояние изоляции |
| `-CheckServices` | Проверить DNS-разрешение доменов сервисов |
| `-Recent` | Показать последние URL лаунчера |
| `-ProfileName` | Имя профиля внутри `%LOCALAPPDATA%\Chrome-Max\Profiles` |
| `-Strategy` | `Strict` блокирует VPN-адаптеры для браузера и выбранных приложений; `Services` ставит маршруты только для доменов из списка |
| `-CreateStrategy` | Создать пользовательскую стратегию с `-StrategyMode`, повторяемым `-Domain` и необязательным `-Network` |
| `-ListStrategies` | Показать встроенные и пользовательские стратегии |
| `-DeleteStrategy` | Удалить пользовательскую стратегию |
| `-StrategyScript` | Запустить скрипт стратегии (PowerShell, cmd или исполняемый файл) |
| `-StrategyCommand` | Команда и аргументы интерпретатора для стратегии на другом языке |
| `-DomainsFile` | Передать скрипту/режиму `Services` файл доменов, по одному на строку |
| `-SaveConfig` | Сохранить выбранную сеть и имя профиля в `settings.json` |
| `-Remove` | Удалить правила firewall и маршруты изоляции |
| `-NoTui` | Без меню; браузер — первый найденный |
| `-Network` | Сеть для bypass (подстрочное совпадение; иначе автодетект) |
| `-Apps` | Имена приложений для изоляции (подстрочное совпадение) |
| `-NoIsolate` | Не трогать firewall и маршруты |

---

## Важно

- Linux-скрипт рассчитан на одного пользователя (имя берётся из `SUDO_USER`, иначе — текущий).
- `DNS` внутри namespace жёстко задан (`1.1.1.1`, `8.8.8.8`), `IPv6` отключён.
- При старте выполняется проверка, что default-маршрут реально идёт через физический WAN; иначе запуск прерывается и окружение сносится.
- На Windows host-routes работают по доменам из списка; трафик приложения к прочим доменам, идущий через VPN, блокируется правилом firewall. Это «жёсткая» изоляция: если приложению нужны сторонние CDN вне списка, добавь их в `$script:GovDomains` в скрипте.
- Страница `--status` открывается в браузере с изолированным профилем, обновляется раз в 15 секунд и показывает интерфейсы `tun*`, `tap*`, `wg*`, `awg*`, `amn*`, `wintun*`, Tailscale, ZeroTier и другие распознанные VPN-интерфейсы.
- Linux-исключение для zapret использует `DESYNC_MARK`, который должен совпадать со значением активной конфигурации. Windows `winws` управляет перехватом через WinDivert filters; лаунчер обнаруживает `winws`, но не переписывает пользовательскую конфигурацию zapret.
- Linux TUI предлагает стратегии `strict` и `services`; выбор сохраняется через `--save-config`. Стратегия `services` разрешает только DNS и IP-адреса доменов из файла списка, остальные соединения закрывает.
- В `services` DNS-адреса доменов фиксируются при запуске. Общие CDN-IP могут обслуживать и другие имена; при изменении IP перезапусти лаунчер.
- Пользовательские стратегии хранятся в `~/.config/chrome-max/strategies/` на Linux и `%LOCALAPPDATA%\Chrome-Max\Strategies` на Windows. Стратегия `services` использует собственный список доменов; Linux сохраняет также выбранный WAN.
- Стратегия-скрипт получает путь к документу доменов как первый аргумент и в `MAXBROWSER_DOMAINS_FILE`; он выводит `MODE=strict` или `MODE=services`, необязательные `WAN=имя` и повторяемые строки `DOMAIN=имя`. На Linux скрипт должен быть исполняемым и иметь shebang; на Windows для Python и других интерпретаторов используй `-StrategyCommand`.
- Linux запускает стратегию от имени пользователя из `SUDO_USER`; Windows запускает её в контексте текущего PowerShell. Подключай только свои доверенные скрипты.
- Пользовательские домены Linux добавляются по одному в `~/.config/chrome-max/domains`.
- Пользовательские домены Windows добавляются по одному в `%LOCALAPPDATA%\Chrome-Max\domains.txt`.

