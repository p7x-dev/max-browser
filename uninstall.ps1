param([switch]$CurrentUser)
$ErrorActionPreference = 'Stop'

if ($CurrentUser) {
    $target = Join-Path $env:LOCALAPPDATA 'Programs\MaxBrowser'
    $shortcutPath = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Chrome Max.lnk'
} else {
    $target = Join-Path $env:ProgramFiles 'MaxBrowser'
    $shortcutPath = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Chrome Max.lnk'
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Для удаления из Program Files запусти PowerShell от имени администратора или используй -CurrentUser.'
    }
}

Remove-Item -LiteralPath $shortcutPath -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
Write-Host 'Chrome Max launcher удалён. Сохранённые профили и правила изоляции не удалены.'
