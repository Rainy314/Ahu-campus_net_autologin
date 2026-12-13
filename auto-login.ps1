#Requires -Version 5.1
#Requires -PSEdition Desktop
param(
    [ValidateRange(1, 10)][int]$MaxAttempts = 5,
    [ValidateRange(1, 60)][int]$RetrySeconds = 5,
    [switch]$ForceLogin,
    [switch]$OnReturn
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'campus-common.ps1')
exit (Invoke-CampusLocked {
    if ($OnReturn) {
        $marker = Get-Item -LiteralPath (Join-Path $PSScriptRoot '.last-logout') -ErrorAction SilentlyContinue
        if ($marker -and $marker.LastWriteTimeUtc -gt [datetime]::UtcNow.AddMinutes(-1)) {
            Write-CampusLog '[INFO] Skipping network reconnect after a recent logout request.'
            return 0
        }
        Write-CampusLog '[INFO] The bound campus network reconnected.'
    }
    Invoke-CampusLogin -MaxAttempts $MaxAttempts -RetrySeconds $RetrySeconds -ForceLogin:$ForceLogin
})
