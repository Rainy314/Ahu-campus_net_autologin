#Requires -Version 5.1
#Requires -PSEdition Desktop

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'campus-common.ps1')
exit (Invoke-CampusLocked { Invoke-CampusLogout })
