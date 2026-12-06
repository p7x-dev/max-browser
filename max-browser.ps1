param(
    [string]$Url = 'https://web.max.ru/',
    [string]$Profile = "$env:LOCALAPPDATA\Chrome-Max\Profile",
    [switch]$Ephemeral
)

$ErrorActionPreference = 'Stop'

$candidates = @(
    @{ Name = 'Google Chrome'; Paths = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") },
    @{ Name = 'Microsoft Edge'; Paths = @("$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe", "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe") },
    @{ Name = 'Brave'; Paths = @("$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe", "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe") },
    @{ Name = 'Chromium'; Paths = @("$env:ProgramFiles\Chromium\Application\chrome.exe", "$env:LOCALAPPDATA\Chromium\Application\chrome.exe") },
    @{ Name = 'Vivaldi'; Paths = @("$env:ProgramFiles\Vivaldi\Application\vivaldi.exe", "$env:LOCALAPPDATA\Vivaldi\Application\vivaldi.exe") }
)

$browser = $null
foreach ($candidate in $candidates) {
    foreach ($path in $candidate.Paths) {
        if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) {
            $browser = $path
            Write-Host "Браузер: $($candidate.Name)"
            break
        }
    }
    if ($browser) { break }
}

if (-not $browser) {
    foreach ($name in @('chrome.exe', 'msedge.exe', 'brave.exe', 'vivaldi.exe', 'chromium.exe')) {
        $found = Get-Command $name -ErrorAction SilentlyContinue
        if ($found) { $browser = $found.Source; Write-Host "Браузер: $name"; break }
    }
}

if (-not $browser) { throw 'Chrome, Edge, Brave, Chromium или Vivaldi не найдены.' }

if ($Ephemeral) {
    $Profile = Join-Path $env:TEMP ("chrome-max-" + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $Profile | Out-Null

# Windows launcher uses a dedicated browser profile. Windows VPN routing is
# controlled by system route metrics; this launcher does not claim per-app
# VPN bypass or modify host routes/firewall configuration.
$arguments = @("--user-data-dir=$Profile", '--new-window', $Url)
Start-Process -FilePath $browser -ArgumentList $arguments
