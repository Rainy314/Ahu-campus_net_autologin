#Requires -Version 5.1
#Requires -PSEdition Desktop

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'campus-common.ps1')

try {
    $settings = Get-CampusConfiguration
    $campus = Get-CampusInterface $settings
    $profile = Get-CampusNetworkProfile $campus.AdapterId
    Write-Host ('Windows network profile: ' + $profile.Name)
    Write-Host ('Network adapter: ' + $campus.AdapterName)
    Write-Host ('Configured campus portal: ' + $settings.PortalIp)
    $answer = Read-Host 'After checking the official campus network and portal address, type BIND to save this local connection'
    if ($answer -cne 'BIND') {
        Write-Host 'Network binding cancelled.'
        exit 1
    }

    $binding = [pscustomobject]@{
        AdapterId = $campus.AdapterId.ToString('D')
        NetworkId = $profile.NetworkId.ToString('D')
    }
    $current = Get-CampusInterface $settings
    Assert-CampusNetwork $current $binding
    $path = Join-Path $PSScriptRoot 'campus.network.json'
    $binding | ConvertTo-Json | Set-Content -LiteralPath $path -Encoding UTF8
    Write-Host '[OK] Campus network binding saved locally.'
} catch {
    Write-Host "[FAIL] $(Get-CampusFailureReason $_)"
    exit 1
}
