#Requires -Version 5.1
#Requires -PSEdition Desktop
param([switch]$OnCampusReturn)

$ErrorActionPreference = 'Stop'
$startup = [Environment]::GetFolderPath('Startup', 'Create')
if (-not $startup) { throw 'Cannot find the Windows Startup folder for the current user.' }

$path = Join-Path $startup 'AutoLogin-DrCOM.lnk'
$legacyPath = Join-Path $startup 'AutoLogin-DrCOM.bat'
$loginScript = Join-Path $PSScriptRoot 'auto-login.ps1'
if (-not (Test-Path -LiteralPath $loginScript -PathType Leaf)) { throw 'Cannot find auto-login.ps1.' }

if ($OnCampusReturn) {
    . (Join-Path $PSScriptRoot 'campus-common.ps1')
    $network = (Get-CampusNetworkBinding).NetworkId.ToString('B')
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    $definition = $scheduler.NewTask(0)
    $definition.RegistrationInfo.Description = 'Sign in when the bound Windows campus network connects.'
    $definition.Settings.DisallowStartIfOnBatteries = $false
    $definition.Settings.StopIfGoingOnBatteries = $false
    $definition.Settings.ExecutionTimeLimit = 'PT3M'
    $definition.Settings.MultipleInstances = 2
    $definition.Principal.UserId = $sid
    $definition.Principal.LogonType = 3
    $trigger = $definition.Triggers.Create(0)
    $query = "*[System[EventID=10000] and EventData[Data[@Name='Guid']='$network']]"
    $trigger.Subscription = "<QueryList><Query><Select Path='Microsoft-Windows-NetworkProfile/Operational'>$query</Select></Query></QueryList>"
    $action = $definition.Actions.Create(0)
    $action.Path = Join-Path $PSHOME 'powershell.exe'
    $action.Arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $loginScript + '" -OnReturn -MaxAttempts 3 -RetrySeconds 2'
    $action.WorkingDirectory = $PSScriptRoot
    $null = $scheduler.GetFolder('\').RegisterTaskDefinition("AHU-Campus-Return-$sid", $definition, 6, $sid, $null, 3)
    Write-Host '[OK] Campus network reconnect is enabled.'
    return
}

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
