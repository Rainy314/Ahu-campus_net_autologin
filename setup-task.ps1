#Requires -Version 5.1
#Requires -PSEdition Desktop

$ErrorActionPreference = 'Stop'
$startup = [Environment]::GetFolderPath('Startup', 'Create')
if (-not $startup) { throw 'Cannot find the Windows Startup folder for the current user.' }

$path = Join-Path $startup 'AutoLogin-DrCOM.lnk'
$legacyPath = Join-Path $startup 'AutoLogin-DrCOM.bat'
$loginScript = Join-Path $PSScriptRoot 'auto-login.ps1'
if (-not (Test-Path -LiteralPath $loginScript -PathType Leaf)) { throw 'Cannot find auto-login.ps1.' }

$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($path)
$shortcut.TargetPath = Join-Path $PSHOME 'powershell.exe'
$shortcut.Arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $loginScript + '"'
$shortcut.WorkingDirectory = $PSScriptRoot
$shortcut.Description = 'Sign in to the campus network at Windows sign-in'
$shortcut.Save()

if (Test-Path -LiteralPath $legacyPath -PathType Leaf) {
    Remove-Item -LiteralPath $legacyPath -Force
}
Write-Host '[OK] Auto-login is enabled for the current Windows user.'
