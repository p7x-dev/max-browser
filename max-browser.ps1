#Requires -Version 5.1
<#
.SYNOPSIS
  Запуск браузера в отдельном профиле + изоляция гос-приложений РФ от VPN.

.DESCRIPTION
  В Linux нет прямого аналога netns на Windows. Здесь изоляция реализована
  встроенными средствами:
    * Windows Firewall — правила для конкретного exe: блок исходящего трафика
      на VPN-адаптерах (WireGuard/OpenVPN/TAP/Amnezia/Tailscale/ZeroTier и т.п.);
    * host-routes — /32 маршруты к доменам гос-сервисов через физический
      адаптер с метрикой 1, чтобы они шли мимо туннеля.

  Скрипт показывает базовый TUI: выбор браузера и выбор приложений, которые
  нужно гонять мимо VPN. Требуются права администратора для изоляции.

.PARAMETER Url
  Адрес, который открыть (по умолчанию https://web.max.ru/).

.PARAMETER Profile
  Каталог профиля браузера. По умолчанию %LOCALAPPDATA%\Chrome-Max\Profile.

.PARAMETER Ephemeral
  Временный профиль во %TEMP%, удаляется после запуска (профиль не сохраняется).

.PARAMETER NoTui
  Не задавать вопросы: взять первый найденный браузер и приложения из -Apps.

.PARAMETER Apps
  Имена приложений для изоляции без TUI (подстрочное совпадение).

.PARAMETER Network
  Имя сетевого адаптера для bypass без TUI (подстрочное совпадение).
  По умолчанию — автодетект физического адаптера.

.PARAMETER NoIsolate
  Только запустить браузер, не трогать firewall и маршруты.

.PARAMETER List
  Показать найденные браузеры и гос-приложения и выйти.

.PARAMETER Remove
  Удалить ранее созданные правила firewall и маршруты и выйти.

.PARAMETER Diagnose
  Показать состояние физических/VPN-адаптеров, маршрутов и сохранённой изоляции.

.PARAMETER Status
  Показать отдельный экран состояния сетевых интерфейсов и VPN.

.PARAMETER CheckServices
  Проверить DNS-разрешение доменов из списка.

.PARAMETER ProfileName
  Имя постоянного профиля браузера внутри Chrome-Max\Profiles.

.PARAMETER Strategy
  Strict блокирует для выбранных приложений VPN-адаптеры; Services прокладывает host-routes к доменам из списка.
#>
param(
    [string]$Url = 'https://web.max.ru/',
    [string]$Profile = "$env:LOCALAPPDATA\Chrome-Max\Profile",
    [switch]$Ephemeral,
    [switch]$NoTui,
    [string[]]$Apps = @(),
    [string]$Network = '',
    [string]$Strategy = '',
    [string]$CreateStrategy = '',
    [ValidateSet('Strict', 'Services')][string]$StrategyMode = 'Services',
    [string[]]$Domain = @(),
    [string]$StrategyScript = '',
    [string[]]$StrategyCommand = @(),
    [string]$DomainsFile = '',
    [switch]$ListStrategies,
    [string]$DeleteStrategy = '',
    [switch]$NoIsolate,
    [switch]$List,
    [switch]$Remove,
    [switch]$Diagnose,
    [switch]$Status,
    [switch]$CheckServices,
    [switch]$Recent,
    [string]$ProfileName = 'default',
    [switch]$SaveConfig
)

$ErrorActionPreference = 'Stop'

$script:IsolationDir = Join-Path $env:LOCALAPPDATA 'Chrome-Max'
$script:IsolationState = Join-Path $script:IsolationDir 'isolation.json'
$script:GovDomains = @(
    'max.ru', 'web.max.ru', 'gosuslugi.ru', 'esia.gosuslugi.ru',
    'rustore.ru', 'myoffice.ru', 'myoffice.com', 'sferum.ru'
)
$script:DomainFile = if ($DomainsFile) { $DomainsFile } else { Join-Path $script:IsolationDir 'domains.txt' }
if ($DomainsFile -and -not (Test-Path -LiteralPath $DomainsFile)) { throw "Файл доменов не найден: $DomainsFile" }
if (Test-Path -LiteralPath $script:DomainFile) {
    if ($DomainsFile) { $script:GovDomains = @() }
    $script:GovDomains += @(Get-Content -LiteralPath $script:DomainFile | ForEach-Object { $_.Split('#')[0].Trim() } | Where-Object { $_ -match '^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$' })
    $script:GovDomains = @($script:GovDomains | Sort-Object -Unique)
}
$script:GovKeywords = @(
    'max', 'госуслуг', 'gosuslug', 'rustore', 'мойофис', 'myoffice',
    'сферум', 'sferum', 'vk мессенджер', 'vk messenger'
)
$script:SettingsPath = Join-Path $script:IsolationDir 'settings.json'
$script:RecentPath = Join-Path $script:IsolationDir 'recent-urls.txt'
$script:StrategyDir = Join-Path $script:IsolationDir 'Strategies'

if (Test-Path -LiteralPath $script:SettingsPath) {
    try {
        $settings = Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json
        if (-not $Network -and $settings.Network) { $Network = [string]$settings.Network }
        if ($ProfileName -eq 'default' -and $settings.ProfileName) { $ProfileName = [string]$settings.ProfileName }
        if (-not $Strategy -and $settings.Strategy) { $Strategy = [string]$settings.Strategy }
        if (-not $StrategyScript -and $settings.StrategyScript) { $StrategyScript = [string]$settings.StrategyScript }
        if ($StrategyCommand.Count -eq 0 -and $settings.StrategyCommand) { $StrategyCommand = @($settings.StrategyCommand) }
        if (-not $DomainsFile -and $settings.DomainsFile) {
            $script:DomainFile = [string]$settings.DomainsFile
            $script:GovDomains = @()
            if (Test-Path -LiteralPath $script:DomainFile) {
                $script:GovDomains = @(Get-Content -LiteralPath $script:DomainFile | ForEach-Object { $_.Split('#')[0].Trim() } | Where-Object { $_ -match '^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$' })
            }
        }
    } catch { Write-Warning "Не удалось прочитать настройки $($script:SettingsPath): $_" }
}
if (-not [System.IO.Path]::IsPathRooted($script:DomainFile)) { $script:DomainFile = [System.IO.Path]::GetFullPath($script:DomainFile) }
if ($StrategyScript -and -not [System.IO.Path]::IsPathRooted($StrategyScript)) { $StrategyScript = [System.IO.Path]::GetFullPath($StrategyScript) }
if (-not $Strategy) { $Strategy = 'Strict' }

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-Keyword {
    param([string]$Text, [string[]]$Keywords)
    $t = $Text.ToLower()
    foreach ($k in $Keywords) {
        if ($t -like "*$k*") { return $true }
    }
    return $false
}

function Get-BrowserEngine {
    param([string]$Name, [string]$Path)
    $s = ("$Name $Path").ToLower()
    if ($s -match 'firefox|librewolf|waterfox|icecat|palemoon|seamonkey|basilisk') { return 'firefox' }
    if ($s -match 'chrome|chromium|brave|vivaldi|opera|edge|yandex|thorium|iridium') { return 'chromium' }
    return 'generic'
}

function Find-Browsers {
    $candidates = @(
        @{ Name = 'Google Chrome'; Engine = 'chromium'; Paths = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") },
        @{ Name = 'Microsoft Edge'; Engine = 'chromium'; Paths = @("$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe", "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe") },
        @{ Name = 'Brave'; Engine = 'chromium'; Paths = @("$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe", "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe") },
        @{ Name = 'Chromium'; Engine = 'chromium'; Paths = @("$env:ProgramFiles\Chromium\Application\chrome.exe", "$env:LOCALAPPDATA\Chromium\Application\chrome.exe") },
        @{ Name = 'Vivaldi'; Engine = 'chromium'; Paths = @("$env:ProgramFiles\Vivaldi\Application\vivaldi.exe", "$env:LOCALAPPDATA\Vivaldi\Application\vivaldi.exe") },
        @{ Name = 'Opera'; Engine = 'chromium'; Paths = @("$env:ProgramFiles\Opera\opera.exe", "$env:LOCALAPPDATA\Programs\Opera\opera.exe") },
        @{ Name = 'Yandex'; Engine = 'chromium'; Paths = @("$env:ProgramFiles\Yandex\YandexBrowser\Application\browser.exe", "$env:LOCALAPPDATA\Yandex\YandexBrowser\Application\browser.exe") },
        @{ Name = 'Mozilla Firefox'; Engine = 'firefox'; Paths = @("$env:ProgramFiles\Mozilla Firefox\firefox.exe", "${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe") },
        @{ Name = 'Firefox ESR'; Engine = 'firefox'; Paths = @("$env:ProgramFiles\Mozilla Firefox ESR\firefox.exe", "${env:ProgramFiles(x86)}\Mozilla Firefox ESR\firefox.exe") },
        @{ Name = 'LibreWolf'; Engine = 'firefox'; Paths = @("$env:ProgramFiles\LibreWolf\librewolf.exe", "$env:LOCALAPPDATA\Programs\LibreWolf\librewolf.exe") },
        @{ Name = 'Waterfox'; Engine = 'firefox'; Paths = @("$env:ProgramFiles\Waterfox\waterfox.exe", "$env:LOCALAPPDATA\Programs\Waterfox\waterfox.exe") }
    )
    $result = @()
    $seen = @{}
    foreach ($candidate in $candidates) {
        foreach ($path in $candidate.Paths) {
            if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) {
                $key = $path.ToLower()
                if (-not $seen.ContainsKey($key)) {
                    $seen[$key] = $true
                    $result += [pscustomobject]@{ Name = $candidate.Name; Path = $path; Engine = $candidate.Engine }
                }
                break
            }
        }
    }

    $exeNames = @('chrome.exe', 'msedge.exe', 'brave.exe', 'vivaldi.exe', 'opera.exe', 'firefox.exe', 'librewolf.exe', 'waterfox.exe', 'browser.exe', 'chromium.exe')
    $regRoots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths'
    )
    foreach ($root in $regRoots) {
        foreach ($exe in $exeNames) {
            $entry = Get-ItemProperty -Path (Join-Path $root $exe) -ErrorAction SilentlyContinue
            if (-not $entry) { continue }
            $p = $entry.'(default)'
            if (-not ($p -and (Test-Path -LiteralPath $p -PathType Leaf))) { continue }
            $key = $p.ToLower()
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $nm = [System.IO.Path]::GetFileNameWithoutExtension($p)
            $result += [pscustomobject]@{ Name = $nm; Path = $p; Engine = (Get-BrowserEngine -Name $nm -Path $p) }
        }
    }

    if ($result.Count -eq 0) {
        foreach ($exe in $exeNames) {
            $found = Get-Command $exe -ErrorAction SilentlyContinue
            if ($found) {
                $result += [pscustomobject]@{ Name = $exe; Path = $found.Source; Engine = (Get-BrowserEngine -Name $exe -Path $found.Source) }
                break
            }
        }
    }
    return $result
}

function Find-GovApps {
    $found = @()
    $wsh = New-Object -ComObject WScript.Shell
    $shortcutDirs = @(
        "$env:ProgramData\Microsoft\Windows\Start Menu\Programs",
        "$env:APPDATA\Microsoft\Windows\Start Menu\Programs"
    )
    foreach ($dir in $shortcutDirs) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $links = Get-ChildItem -Path $dir -Recurse -Filter *.lnk -ErrorAction SilentlyContinue
        foreach ($link in $links) {
            try { $shortcut = $wsh.CreateShortcut($link.FullName) } catch { continue }
            $target = $shortcut.TargetPath
            $text = "$($link.BaseName) $target"
            if (Test-Keyword $text $script:GovKeywords) {
                if ($target -and (Test-Path -LiteralPath $target -PathType Leaf)) {
                    $found += [pscustomobject]@{ Name = $link.BaseName; Path = $target }
                }
            }
        }
    }

    $regPaths = @(
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($rp in $regPaths) {
        $entries = Get-ItemProperty -Path $rp -ErrorAction SilentlyContinue
        foreach ($entry in $entries) {
            $dn = $entry.DisplayName
            if (-not $dn) { continue }
            if (-not (Test-Keyword $dn $script:GovKeywords)) { continue }
            $exe = $null
            if ($entry.DisplayIcon) {
                $exe = ($entry.DisplayIcon -replace ',\d+$', '').Trim('"')
            }
            if (-not $exe -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
                if ($entry.InstallLocation -and (Test-Path -LiteralPath $entry.InstallLocation)) {
                    $cand = Get-ChildItem -Path $entry.InstallLocation -Filter *.exe -File -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($cand) { $exe = $cand.FullName }
                }
            }
            $found += [pscustomobject]@{ Name = $dn; Path = $exe }
        }
    }

    return $found |
        Where-Object { $_.Name -notmatch 'chrome-max|max-browser' } |
        Sort-Object Name -Unique
}

function Get-VpnAdapters {
    $pattern = 'vpn|wireguard|openvpn|\btun\w*|\btap\w*|\bwg\w*|wintun|amnezia|\bamn\w*|\bawg\w*|tailscale|zerotier|\bzt\w*|nordlynx|mullvad|ppp|ipsec|tunnel'
    return @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceDescription -match $pattern -or $_.Name -match $pattern
    })
}

function Get-ZapretProcesses {
    return @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(winws2?|nfqws2?|zapret)' })
}

function Get-PhysicalRoute {
    param([int]$InterfaceIndex = 0)
    $vpnIndexes = @((Get-VpnAdapters).ifIndex)
    $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Where-Object {
        $_.NextHop -ne '0.0.0.0' -and $vpnIndexes -notcontains $_.InterfaceIndex -and
        ($InterfaceIndex -eq 0 -or $_.InterfaceIndex -eq $InterfaceIndex)
    })
    if ($routes.Count -eq 0) { return $null }
    $scored = foreach ($r in $routes) {
        $ifMetric = 0
        $iface = Get-NetIPInterface -InterfaceIndex $r.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
        if ($iface) { $ifMetric = [int]$iface.InterfaceMetric }
        [pscustomobject]@{ Route = $r; Score = ([int]$r.RouteMetric + $ifMetric) }
    }
    return ($scored | Sort-Object Score | Select-Object -First 1).Route
}

function Find-AllNetworks {
    $vpnIndexes = @((Get-VpnAdapters).ifIndex)
    $defaultRoutes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)
    $result = @()
    foreach ($adapter in @(Get-NetAdapter -ErrorAction SilentlyContinue)) {
        $ip = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
        $route = $defaultRoutes | Where-Object { $_.InterfaceIndex -eq $adapter.ifIndex -and $_.NextHop -ne '0.0.0.0' } | Select-Object -First 1
        $isVpn = $vpnIndexes -contains $adapter.ifIndex
        $hasIp = ($ip -and $ip.IPAddress)
        $hasDefault = ($null -ne $route)
        $usable = (-not $isVpn) -and $hasIp -and $hasDefault
        $reason = ''
        if ($isVpn) { $reason = 'VPN/туннель — исключается' }
        elseif (-not $hasIp) { $reason = 'нет IPv4-адреса' }
        elseif (-not $hasDefault) { $reason = 'нет маршрута по умолчанию' }
        $ipText = if ($hasIp) { $ip.IPAddress } else { '—' }
        $gwText = if ($hasDefault) { $route.NextHop } else { '—' }
        $desc = "$($adapter.InterfaceDescription); $($adapter.Status); IPv4 $ipText; gw $gwText"
        if (-not $usable) { $desc = "$desc [$reason]" }
        $result += [pscustomobject]@{
            Name           = $adapter.Name
            Description    = $desc
            InterfaceIndex = $adapter.ifIndex
            NextHop        = if ($hasDefault) { $route.NextHop } else { $null }
            IPAddress      = $ipText
            Usable         = $usable
        }
    }
    return $result
}

function Select-Browser {
    param([array]$Browsers)
    if ($Browsers.Count -eq 1) { return $Browsers[0] }
    Write-Host 'Доступные браузеры:'
    for ($i = 0; $i -lt $Browsers.Count; $i++) {
        Write-Host ("  {0,2}) {1} [{2}]  ({3})" -f ($i + 1), $Browsers[$i].Name, $Browsers[$i].Engine, $Browsers[$i].Path)
    }
    $ans = Read-Host "Выбор [1]"
    if (-not $ans) { return $Browsers[0] }
    $n = 0
    if ([int]::TryParse($ans, [ref]$n) -and $n -ge 1 -and $n -le $Browsers.Count) {
        return $Browsers[$n - 1]
    }
    return $Browsers[0]
}

function Select-Apps {
    param([array]$Apps)
    if ($Apps.Count -eq 0) { return @() }
    Write-Host 'Найденные гос-приложения РФ (маршрут мимо VPN):'
    for ($i = 0; $i -lt $Apps.Count; $i++) {
        Write-Host ("  {0,2}) {1}" -f ($i + 1), $Apps[$i].Name)
    }
    $ans = Read-Host 'Номера через пробел/запятую, all или пусто для пропуска'
    if (-not $ans) { return @() }
    if ($ans -match '^\s*none\s*$') { return @() }
    if ($ans -match 'all') { return $Apps }
    $selected = @()
    foreach ($tok in ($ans -split '[, ]+' | Where-Object { $_ })) {
        $n = 0
        if ([int]::TryParse($tok, [ref]$n) -and $n -ge 1 -and $n -le $Apps.Count) {
            $selected += $Apps[$n - 1]
        }
    }
    return $selected
}

function Select-Network {
    param([array]$Networks)
    if ($Networks.Count -eq 0) { return $null }
    Write-Host 'Сетевые интерфейсы (через какой ходить мимо VPN):'
    Write-Host '   0) автодетект — первый подходящий физический интерфейс'
    for ($i = 0; $i -lt $Networks.Count; $i++) {
        Write-Host ("  {0,2}) {1,-16} {2}" -f ($i + 1), $Networks[$i].Name, $Networks[$i].Description)
    }
    $ans = Read-Host 'Выбор [0]'
    if (-not $ans) { return $null }
    $n = 0
    if ([int]::TryParse($ans, [ref]$n) -and $n -ge 1 -and $n -le $Networks.Count) {
        $chosen = $Networks[$n - 1]
        if (-not $chosen.Usable) {
            Write-Warning "Интерфейс $($chosen.Name) недоступен для bypass; беру автодетект."
            return $null
        }
        return $chosen
    }
    return $null
}

function Enable-Isolation {
    param([array]$SelectedApps, [array]$VpnAdapters, $PhysicalRoute)

    $state = [pscustomobject]@{
        FirewallRules = @()
        Routes        = @()
    }

    foreach ($app in $SelectedApps) {
        if (-not $app.Path -or -not (Test-Path -LiteralPath $app.Path -PathType Leaf)) { continue }
        $safe = ($app.Name -replace '[^\w\-]', '_')
        foreach ($vpn in $VpnAdapters) {
            $ruleName = "chrome-max-block-$safe-$($vpn.Name)"
            if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
                New-NetFirewallRule -DisplayName $ruleName -Direction Outbound `
                    -Program $app.Path -InterfaceAlias $vpn.Name -Action Block -Profile Any `
                    -ErrorAction SilentlyContinue | Out-Null
            }
            $state.FirewallRules += $ruleName
        }
    }

    foreach ($domain in $script:GovDomains) {
        $ips = @()
        try {
            $ips = [System.Net.Dns]::GetHostAddresses($domain) |
                Where-Object { $_.AddressFamily -eq 'InterNetwork' } |
                ForEach-Object { $_.IPAddressToString }
        } catch { $ips = @() }
        foreach ($ip in ($ips | Sort-Object -Unique)) {
            $dest = "$ip/32"
            try {
                New-NetRoute -DestinationPrefix $dest `
                    -InterfaceIndex $PhysicalRoute.InterfaceIndex `
                    -NextHop $PhysicalRoute.NextHop -RouteMetric 1 `
                    -PolicyStore ActiveStore -ErrorAction Stop | Out-Null
            } catch { }
            $state.Routes += $dest
        }
    }

    New-Item -ItemType Directory -Force -Path $script:IsolationDir | Out-Null
    $state | ConvertTo-Json -Depth 4 | Set-Content -Path $script:IsolationState -Encoding UTF8
}

function Disable-Isolation {
    if (-not (Test-Path -LiteralPath $script:IsolationState)) {
        Write-Host 'Сохранённой изоляции нет.'
        return
    }
    $state = Get-Content -LiteralPath $script:IsolationState -Raw | ConvertFrom-Json
    foreach ($rule in @($state.FirewallRules)) {
        if ($rule) { Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue }
    }
    foreach ($dest in @($state.Routes)) {
        if ($dest) { Remove-NetRoute -DestinationPrefix $dest -Confirm:$false -ErrorAction SilentlyContinue }
    }
    Remove-Item -LiteralPath $script:IsolationState -Force -ErrorAction SilentlyContinue
    Write-Host 'Изоляция удалена.'
}

function New-StatusPage {
    param([array]$Networks, [array]$VpnAdapters, $PhysicalRoute)
    $rows = foreach ($network in $Networks) {
        $type = if (@($VpnAdapters | ForEach-Object { $_.ifIndex }) -contains $network.InterfaceIndex) { 'VPN' } else { 'Физический / другой' }
        $status = if ($network.Usable) { 'готов' } else { 'недоступен' }
        '<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td></tr>' -f `
            [System.Net.WebUtility]::HtmlEncode([string]$network.Name),
            [System.Net.WebUtility]::HtmlEncode($type),
            [System.Net.WebUtility]::HtmlEncode([string]$network.IPAddress),
            [System.Net.WebUtility]::HtmlEncode([string]$network.NextHop),
            [System.Net.WebUtility]::HtmlEncode($status)
    }
    $routeText = 'Автодетект физического маршрута'
    if ($PhysicalRoute) {
        $adapter = Get-NetAdapter -InterfaceIndex $PhysicalRoute.InterfaceIndex -ErrorAction SilentlyContinue
        $routeText = "Физический маршрут: $($adapter.Name) через $($PhysicalRoute.NextHop)"
    }
    $routeText = [System.Net.WebUtility]::HtmlEncode($routeText)
    $zapret = @(Get-ZapretProcesses)
    if ($zapret.Count) {
        $zapretText = 'Обнаружены процессы: ' + (($zapret | ForEach-Object { $_.ProcessName }) -join ', ') + '. WinDivert фильтры zapret требуют исключить физический интерфейс в конфигурации zapret; лаунчер не меняет чужую конфигурацию.'
    } else { $zapretText = 'Активные процессы zapret / zapret2 не обнаружены.' }
    $zapretText = [System.Net.WebUtility]::HtmlEncode($zapretText)
    $strategyText = [System.Net.WebUtility]::HtmlEncode("$script:StrategyName ($script:StrategyMode)")
    $html = @"
<!doctype html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="refresh" content="15"><title>Состояние сети — Chrome Max</title>
<style>body{font:16px system-ui,sans-serif;background:#101722;color:#e8eef5;margin:2rem}h1{font-size:1.6rem}.card{background:#1b2735;border:1px solid #334456;border-radius:12px;padding:1rem;margin:1rem 0}table{width:100%;border-collapse:collapse}th,td{text-align:left;padding:.65rem;border-bottom:1px solid #334456}.vpn{color:#ffbd69}.ok{color:#8ee0ad}</style></head><body>
<h1>Состояние сети</h1><p>Chrome Max · обновление каждые 15 секунд · Windows</p><section class="card"><table><thead><tr><th>Интерфейс</th><th>Тип</th><th>IPv4</th><th>Шлюз</th><th>Состояние</th></tr></thead><tbody>
$($rows -join "`n")
</tbody></table></section><section class="card"><h2>Маршрутизация Chrome Max</h2><p class="ok">$routeText</p><p>Стратегия: $strategyText. Подходящие VPN-интерфейсы отмечены в таблице: tun, tap, wg, awg, amn, Wintun и другие.</p></section><section class="card"><h2>Zapret / zapret2</h2><p>$zapretText</p></section></body></html>
"@
    New-Item -ItemType Directory -Force -Path $script:IsolationDir | Out-Null
    $path = Join-Path $script:IsolationDir 'status.html'
    Set-Content -LiteralPath $path -Value $html -Encoding UTF8
    return $path
}

# ----- main -------------------------------------------------------------------

if ($ProfileName -notmatch '^[A-Za-z0-9._-]+$') { throw 'ProfileName допускает только латиницу, цифры, точку, подчёркивание и дефис.' }

if ($ListStrategies) {
    Write-Host 'Встроенные стратегии: Strict, Services'
    if (Test-Path -LiteralPath $script:StrategyDir) {
        Get-ChildItem -LiteralPath $script:StrategyDir -Filter '*.conf' -File | ForEach-Object { Write-Host "Пользовательская: $($_.BaseName)" }
    }
    return
}

if ($DeleteStrategy) {
    if ($DeleteStrategy -notmatch '^[A-Za-z0-9._-]+$' -or $DeleteStrategy -in @('Strict', 'Services')) { throw 'Укажи имя пользовательской стратегии.' }
    Remove-Item -LiteralPath (Join-Path $script:StrategyDir "$DeleteStrategy.conf") -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $script:StrategyDir "$DeleteStrategy.domains") -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $saved = Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json
            if ($saved.Strategy -eq $DeleteStrategy) {
                $saved.Strategy = 'Strict'
                $saved | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
            }
        } catch { Write-Warning "Не удалось обновить настройки стратегии: $_" }
    }
    Write-Host "Удалена стратегия $DeleteStrategy (если она существовала)."
    return
}

if ($CreateStrategy) {
    if ($CreateStrategy -notmatch '^[A-Za-z0-9._-]+$' -or $CreateStrategy -in @('Strict', 'Services')) { throw 'Укажи уникальное имя стратегии латиницей; Strict и Services зарезервированы.' }
    $validDomains = @($Domain | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$' } | Sort-Object -Unique)
    if (@($Domain).Count -ne $validDomains.Count) { throw 'В списке есть недопустимый домен.' }
    if ($StrategyMode -eq 'Services' -and $validDomains.Count -eq 0) { throw 'Для Services-стратегии укажи хотя бы один -Domain.' }
    New-Item -ItemType Directory -Force -Path $script:StrategyDir | Out-Null
    "MODE=$StrategyMode`nWAN=$Network" | Set-Content -LiteralPath (Join-Path $script:StrategyDir "$CreateStrategy.conf") -Encoding UTF8
    $validDomains | Set-Content -LiteralPath (Join-Path $script:StrategyDir "$CreateStrategy.domains") -Encoding UTF8
    Write-Host "Создана стратегия $CreateStrategy ($StrategyMode)."
    return
}

if ($Remove) {
    if (-not (Test-Admin)) { throw 'Для удаления изоляции нужны права администратора.' }
    Disable-Isolation
    return
}

if ($StrategyScript -or $StrategyCommand.Count -gt 0) {
    if (-not (Test-Path -LiteralPath $script:DomainFile)) { throw 'Для strategy script укажи существующий -DomainsFile.' }
    $script:StrategyName = if ($StrategyScript) { Split-Path -Leaf $StrategyScript } else { $StrategyCommand[0] }
    $env:MAXBROWSER_PLATFORM = 'Windows'
    $env:MAXBROWSER_DOMAINS_FILE = $script:DomainFile
    $env:MAXBROWSER_WAN = $Network
    if ($StrategyCommand.Count -gt 0) {
        $commandArgs = @($StrategyCommand | Select-Object -Skip 1) + @($script:DomainFile)
        $strategyOutput = & $StrategyCommand[0] @commandArgs
    } else {
        $strategyOutput = & $StrategyScript $script:DomainFile
    }
    $modeSeen = $false
    foreach ($line in $strategyOutput) {
        if ($line -match '^MODE=(Strict|Services)$') { $script:StrategyMode = $Matches[1]; $modeSeen = $true }
        elseif ($line -match '^WAN=([A-Za-z0-9 _.-]+)$' -and -not $Network) { $Network = $Matches[1] }
        elseif ($line -match '^DOMAIN=(.+)$') {
            $domainValue = $Matches[1].Trim()
            if ($domainValue -notmatch '^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$') { throw "Strategy script вернул недопустимый домен: $domainValue" }
            $script:GovDomains += $domainValue
        }
    }
    if (-not $modeSeen) { throw 'Strategy script обязан вывести MODE=Strict или MODE=Services.' }
    $script:GovDomains = @($script:GovDomains | Sort-Object -Unique)
    if ($script:StrategyMode -eq 'Services' -and $script:GovDomains.Count -eq 0) { throw 'Для Services strategy нужны домены в -DomainsFile или DOMAIN= в выводе.' }
}

if ($Strategy -ieq 'Strict') { $Strategy = 'Strict' }
elseif ($Strategy -ieq 'Services') { $Strategy = 'Services' }
if (-not ($StrategyScript -or $StrategyCommand.Count -gt 0)) {
  $script:StrategyName = $Strategy
  $script:StrategyMode = $Strategy
}
if (-not ($StrategyScript -or $StrategyCommand.Count -gt 0) -and $Strategy -notin @('Strict', 'Services')) {
    if ($Strategy -notmatch '^[A-Za-z0-9._-]+$') { throw 'Недопустимое имя стратегии.' }
    $strategyFile = Join-Path $script:StrategyDir "$Strategy.conf"
    if (-not (Test-Path -LiteralPath $strategyFile)) { throw "Стратегия '$Strategy' не найдена. Используй -ListStrategies." }
    $custom = @{}
    foreach ($line in (Get-Content -LiteralPath $strategyFile)) {
        $parts = $line -split '=', 2
        if ($parts.Count -eq 2) { $custom[$parts[0].Trim()] = $parts[1].Trim() }
    }
    switch ([string]$custom.MODE.ToLowerInvariant()) {
        'strict' { $script:StrategyMode = 'Strict' }
        'services' { $script:StrategyMode = 'Services' }
        default { throw "Некорректный MODE в $strategyFile." }
    }
    if (-not $Network -and $custom.WAN) { $Network = $custom.WAN }
    if ($script:StrategyMode -eq 'Services') {
        $strategyDomains = Join-Path $script:StrategyDir "$Strategy.domains"
        $script:GovDomains = @()
        if (Test-Path -LiteralPath $strategyDomains) {
            $script:GovDomains = @(Get-Content -LiteralPath $strategyDomains | ForEach-Object { $_.Split('#')[0].Trim() } | Where-Object { $_ -match '^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$' })
        }
        if ($script:GovDomains.Count -eq 0) { throw "У стратегии '$Strategy' нет допустимых доменов." }
    }
}

if ($Recent) {
    if (Test-Path -LiteralPath $script:RecentPath) { Get-Content -LiteralPath $script:RecentPath -Tail 20 }
    else { Write-Host 'История URL пока пуста.' }
    return
}


if ($CheckServices) {
    $failed = $false
    foreach ($domain in $script:GovDomains) {
        try {
            $ips = [System.Net.Dns]::GetHostAddresses($domain) | Where-Object { $_.AddressFamily -eq 'InterNetwork' }
            if ($ips) { Write-Host "[OK] DNS $domain -> $($ips[0].IPAddressToString)" }
            else { Write-Host "[FAIL] DNS $domain"; $failed = $true }
        } catch { Write-Host "[FAIL] DNS $domain"; $failed = $true }
    }
    if ($failed) { exit 1 }
    return
}

if ($Diagnose) {
    Write-Host 'VPN-адаптеры:'
    $vpns = @(Get-VpnAdapters)
    if ($vpns.Count) { $vpns | ForEach-Object { Write-Host "  $($_.Name) [$($_.InterfaceDescription)]" } }
    else { Write-Host '  не найдены' }
    Write-Host 'Маршруты по умолчанию:'
    Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        ForEach-Object { $a = Get-NetAdapter -InterfaceIndex $_.InterfaceIndex -ErrorAction SilentlyContinue; Write-Host "  $($a.Name): via $($_.NextHop), metric $($_.RouteMetric)" }
    if (Test-Path -LiteralPath $script:IsolationState) { Write-Host "Состояние изоляции: $($script:IsolationState)" }
    else { Write-Host 'Сохранённые правила изоляции не найдены.' }
    $zapret = @(Get-ZapretProcesses)
    if ($zapret.Count) { Write-Warning ("Обнаружен zapret/winws: " + (($zapret | ForEach-Object { $_.ProcessName }) -join ', ') + '. Для bypass требуется исключить физический интерфейс в WinDivert filter zapret.') }
    else { Write-Host 'zapret / zapret2: процессы не обнаружены.' }
    return
}

$browsers = @(Find-Browsers)
$govApps = @(Find-GovApps)
$networks = @(Find-AllNetworks)

if ($List) {
    if ($networks.Count -gt 0) {
        Write-Host 'Сетевые интерфейсы:'
        $networks | ForEach-Object { Write-Host ("  - {0,-16} {1}" -f $_.Name, $_.Description) }
    } else {
        Write-Host 'Сетевые интерфейсы: не найдены'
    }
    if ($browsers.Count -gt 0) {
        Write-Host 'Браузеры:'
        $browsers | ForEach-Object { Write-Host ("  - {0} [{1}] ({2})" -f $_.Name, $_.Engine, $_.Path) }
    } else {
        Write-Host 'Браузеры: не найдены'
    }
    if ($govApps.Count -gt 0) {
        Write-Host 'Гос-приложения РФ:'
        $govApps | ForEach-Object { Write-Host ("  - {0} ({1})" -f $_.Name, $_.Path) }
    } else {
        Write-Host 'Гос-приложения РФ: не найдены'
    }
    return
}

$script:LaunchMutex = [System.Threading.Mutex]::new($false, 'Local\ChromeMaxLaunch')
if (-not $script:LaunchMutex.WaitOne(0)) { throw 'Другой экземпляр max-browser уже выполняет настройку изоляции.' }

if ($browsers.Count -eq 0) {
    throw 'Браузеры (Chrome/Edge/Brave/Chromium/Vivaldi/Opera/Yandex/Firefox/LibreWolf/Waterfox) не найдены.'
}

if ($NoTui) {
    $chosenBrowser = $browsers[0]
    if ($Apps.Count -gt 0) {
        $selectedApps = @($govApps | Where-Object {
            $app = $_
            $Apps | Where-Object { $app.Name -like "*$_*" }
        })
    } else {
        $selectedApps = @()
    }
} else {
    $chosenBrowser = Select-Browser -Browsers $browsers
    $selectedApps = @(Select-Apps -Apps $govApps)
}

if ($script:StrategyMode -eq 'Strict' -and -not $NoIsolate -and @($selectedApps | Where-Object { $_.Path -eq $chosenBrowser.Path }).Count -eq 0) {
    $selectedApps = @($selectedApps) + @([pscustomobject]@{ Name = $chosenBrowser.Name; Path = $chosenBrowser.Path })
}

$chosenNetwork = $null
if ($NoTui) {
    if ($Network) {
        $chosenNetwork = $networks | Where-Object {
            $_.Name -like "*$Network*" -or $_.Description -like "*$Network*"
        } | Select-Object -First 1
        if ($chosenNetwork -and -not $chosenNetwork.Usable) {
            Write-Warning "Интерфейс $($chosenNetwork.Name) недоступен для bypass; беру автодетект."
            $chosenNetwork = $null
        }
    }
} else {
    $chosenNetwork = Select-Network -Networks $networks
}

if ($Status) {
    $vpnAdapters = @(Get-VpnAdapters)
    if ($chosenNetwork) {
        $statusRoute = [pscustomobject]@{ InterfaceIndex = $chosenNetwork.InterfaceIndex; NextHop = $chosenNetwork.NextHop }
    } else { $statusRoute = Get-PhysicalRoute }
    $statusPath = New-StatusPage -Networks $networks -VpnAdapters $vpnAdapters -PhysicalRoute $statusRoute
    $Url = ([System.Uri]$statusPath).AbsoluteUri
    if ($script:StrategyMode -eq 'Strict' -and @($selectedApps | Where-Object { $_.Path -eq $chosenBrowser.Path }).Count -eq 0) {
        $selectedApps = @($selectedApps) + @([pscustomobject]@{ Name = $chosenBrowser.Name; Path = $chosenBrowser.Path })
    }
    $NoIsolate = $false
    if (-not (Test-Admin)) { throw 'Для status-страницы в изолированном Chrome запусти PowerShell от имени администратора.' }
    Write-Host "Страница статуса: $statusPath"
}

Write-Host "Браузер: $($chosenBrowser.Name) [$($chosenBrowser.Engine)]"
if ($chosenNetwork) {
    Write-Host "Сеть: $($chosenNetwork.Name) — $($chosenNetwork.Description)"
} else {
    Write-Host 'Сеть: автодетект'
}

if ($Ephemeral) {
    $Profile = Join-Path $env:TEMP ("chrome-max-" + [guid]::NewGuid().ToString('N'))
} elseif ($Profile -eq "$env:LOCALAPPDATA\Chrome-Max\Profile") {
    $Profile = Join-Path (Join-Path $script:IsolationDir 'Profiles') $ProfileName
}
New-Item -ItemType Directory -Force -Path $Profile | Out-Null

if ($SaveConfig) {
    New-Item -ItemType Directory -Force -Path $script:IsolationDir | Out-Null
    $savedNetwork = ''
    if ($chosenNetwork) { $savedNetwork = $chosenNetwork.Name }
    [pscustomobject]@{ Network = $savedNetwork; ProfileName = $ProfileName; Strategy = $script:StrategyName; StrategyScript = $StrategyScript; StrategyCommand = @($StrategyCommand); DomainsFile = $script:DomainFile } |
        ConvertTo-Json | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    Write-Host "Настройки сохранены: $($script:SettingsPath)"
}

if ($Url -match '^https?://') {
    New-Item -ItemType Directory -Force -Path $script:IsolationDir | Out-Null
    @((Get-Content -LiteralPath $script:RecentPath -ErrorAction SilentlyContinue), $Url) |
        Where-Object { $_ } | Select-Object -Last 100 | Set-Content -LiteralPath $script:RecentPath -Encoding UTF8
}

if (-not $NoIsolate -and ($selectedApps.Count -gt 0 -or $script:StrategyMode -eq 'Services')) {
    if (-not (Test-Admin)) {
        Write-Warning 'Для изоляции нужны права администратора. Запусти PowerShell от имени администратора. Изоляция пропущена.'
    } else {
        $vpnAdapters = @(Get-VpnAdapters)
        if ($chosenNetwork) {
            $physical = [pscustomobject]@{
                InterfaceIndex = $chosenNetwork.InterfaceIndex
                NextHop        = $chosenNetwork.NextHop
            }
        } else {
            $physical = Get-PhysicalRoute
        }
        if (-not $physical) {
            Write-Warning 'Не найден физический адаптер с маршрутом по умолчанию — изоляция пропущена.'
        } else {
            if ($vpnAdapters.Count -eq 0) {
                Write-Host 'VPN-адаптеры не обнаружены, только маршруты к гос-доменам.'
            } else {
                Write-Host ("VPN-адаптеры: " + (($vpnAdapters | ForEach-Object { $_.Name }) -join ', '))
            }
            Enable-Isolation -SelectedApps $selectedApps -VpnAdapters $vpnAdapters -PhysicalRoute $physical
            Write-Host ("Изолировано приложений: {0}; маршрутов добавлено: см. {1}" -f $selectedApps.Count, $script:IsolationState)
        }
    }
}
if ($script:LaunchMutex) {
    $script:LaunchMutex.ReleaseMutex()
    $script:LaunchMutex.Dispose()
}

switch ($chosenBrowser.Engine) {
    'firefox'  { $argLine = "-profile `"$Profile`" -new-window `"$Url`"" }
    'chromium' { $argLine = "--user-data-dir=`"$Profile`" --new-window `"$Url`"" }
    default    { $argLine = "`"$Url`"" }
}
$browserProcess = Start-Process -FilePath $chosenBrowser.Path -ArgumentList $argLine -PassThru
if ($Status) {
    while (-not $browserProcess.HasExited) {
        Start-Sleep -Seconds 15
        $networks = @(Find-AllNetworks)
        $vpnAdapters = @(Get-VpnAdapters)
        $statusRoute = if ($chosenNetwork) { Get-PhysicalRoute -InterfaceIndex $chosenNetwork.InterfaceIndex } else { Get-PhysicalRoute }
        New-StatusPage -Networks $networks -VpnAdapters $vpnAdapters -PhysicalRoute $statusRoute | Out-Null
        $browserProcess.Refresh()
    }
}
