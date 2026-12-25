param([switch]$CurrentUser)
$ErrorActionPreference = 'Stop'

$source = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($CurrentUser) {
    $target = Join-Path $env:LOCALAPPDATA 'Programs\MaxBrowser'
    $menu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
} else {
    $target = Join-Path $env:ProgramFiles 'MaxBrowser'
    $menu = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Для установки в Program Files запусти PowerShell от имени администратора или используй -CurrentUser.'
    }
}

New-Item -ItemType Directory -Force -Path $target, $menu | Out-Null
Copy-Item -LiteralPath (Join-Path $source 'max-browser.ps1') -Destination (Join-Path $target 'max-browser.ps1') -Force
Copy-Item -LiteralPath (Join-Path $source 'README.md') -Destination (Join-Path $target 'README.md') -Force
Copy-Item -LiteralPath (Join-Path $source 'examples') -Destination (Join-Path $target 'examples') -Recurse -Force
$shortcutPath = Join-Path $menu 'Chrome Max.lnk'
$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = (Get-Command powershell.exe).Source
$shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $target 'max-browser.ps1')`""
$shortcut.WorkingDirectory = $target
$shortcut.Description = 'Chrome Max: отдельный профиль браузера и настройка обхода VPN'
$shortcut.Save()
Write-Host "Установлено: $target"
