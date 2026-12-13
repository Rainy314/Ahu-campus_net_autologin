#Requires -Version 5.1
#Requires -PSEdition Desktop

$ErrorActionPreference = 'Stop'
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$name = "AHU-Campus-Return-$sid"
if (Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false
}
$startup = [Environment]::GetFolderPath('Startup')
if (-not $startup) {
    Write-Host '[OK] No auto-login startup launcher is installed.'
    exit 0
}

foreach ($name in @('AutoLogin-DrCOM.lnk', 'AutoLogin-DrCOM.bat')) {
    $path = Join-Path $startup $name
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Remove-Item -LiteralPath $path -Force
    }
}
Write-Host '[OK] Auto-login is disabled for the current Windows user.'
