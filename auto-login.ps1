#Requires -Version 5.1
#Requires -PSEdition Desktop
param(
    [ValidateRange(1, 10)][int]$MaxAttempts = 5,
    [ValidateRange(1, 60)][int]$RetrySeconds = 5,
    [switch]$ForceLogin
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'campus-common.ps1')
exit (Invoke-CampusLocked { Invoke-CampusLogin -MaxAttempts $MaxAttempts -RetrySeconds $RetrySeconds -ForceLogin:$ForceLogin })
