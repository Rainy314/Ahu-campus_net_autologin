#Requires -Version 5.1
#Requires -PSEdition Desktop

function Stop-CampusOperation([string]$Reason) {
    $exception = New-Object System.Exception($Reason)
    $exception.Data['CampusReason'] = $Reason
    throw $exception
}

function Get-CampusFailureReason($Record) {
    $exception = $Record.Exception
    while ($exception) {
        if ($exception.Data.Contains('CampusReason')) { return [string]$exception.Data['CampusReason'] }
        $exception = $exception.InnerException
    }
    return 'A local operation failed. Check Windows network cmdlets and file access.'
}

function Write-CampusLog([string]$Message) {
    Write-Host $Message
    try {
        $path = Join-Path $PSScriptRoot 'campus-net.log'
        if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt 524288) {
            Move-Item -LiteralPath $path -Destination "$path.old" -Force -ErrorAction Stop
        }
        Add-Content -LiteralPath $path -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message) -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Warning 'Could not write the local log.'
    }
}

function ConvertTo-CampusIPv4([string]$Value) {
    $address = $null
    if ($Value -notmatch '^(?:[0-9]{1,3}\.){3}[0-9]{1,3}$' -or
        -not [System.Net.IPAddress]::TryParse($Value, [ref]$address) -or
        $address.ToString() -cne $Value) {
        return $null
    }
    return $address
}

function ConvertTo-CampusIPv4Number([System.Net.IPAddress]$Address) {
    $bytes = $Address.GetAddressBytes()
    return ([long]$bytes[0] * 16777216 + [long]$bytes[1] * 65536 + [long]$bytes[2] * 256 + $bytes[3])
}

function Get-CampusConfiguration([string]$Path = (Join-Path $PSScriptRoot 'campus.config.json')) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Stop-CampusOperation 'Copy campus.config.example.json to campus.config.json and fill in the campus addresses.'
    }
    try {
        $settings = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } catch {
        Stop-CampusOperation 'Cannot read campus.config.json as JSON.'
    }
    if ($settings -isnot [pscustomobject]) { Stop-CampusOperation 'The settings file must contain one JSON object.' }
    if (-not (ConvertTo-CampusIPv4 $settings.PortalIp)) {
        Stop-CampusOperation 'Set PortalIp to the campus portal IPv4 address in campus.config.json.'
    }
    if (-not (ConvertTo-CampusIPv4 $settings.AccessControllerIp)) {
        Stop-CampusOperation 'Set AccessControllerIp to the campus controller IPv4 address in campus.config.json.'
    }
    if ($settings.AuthPort -isnot [int] -and $settings.AuthPort -isnot [long]) {
        Stop-CampusOperation 'AuthPort must be an integer from 1 to 65535.'
    }
    if ($settings.AuthPort -lt 1 -or $settings.AuthPort -gt 65535) {
        Stop-CampusOperation 'AuthPort must be an integer from 1 to 65535.'
    }
    if ([string]$settings.CampusCidr -notmatch '^(?<address>[^/]+)/(?<prefix>[1-9]|[12][0-9]|3[0-2])$') {
        Stop-CampusOperation 'Set CampusCidr to the actual campus IPv4 network, with a prefix from 1 to 32.'
    }
    $prefix = [int]$Matches.prefix
    $networkAddress = ConvertTo-CampusIPv4 $Matches.address
    if (-not $networkAddress) {
        Stop-CampusOperation 'CampusCidr must be an IPv4 network with a prefix length from 1 to 32.'
    }
    $blockSize = [long][Math]::Pow(2, 32 - $prefix)
    $networkStart = ConvertTo-CampusIPv4Number $networkAddress
    if ($networkStart % $blockSize -ne 0) {
        Stop-CampusOperation 'CampusCidr must start at the network address for its prefix length.'
    }
    return [pscustomobject]@{
        PortalIp = [string]$settings.PortalIp
        AccessControllerIp = [string]$settings.AccessControllerIp
        AuthPort = [int]$settings.AuthPort
        NetworkStart = $networkStart
        NetworkEnd = $networkStart + $blockSize - 1
    }
}

function Get-CampusInterface($Settings) {
    $candidates = @(foreach ($adapter in @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object Status -eq 'Up')) {
        $addresses = @(Get-NetIPAddress -InterfaceIndex $adapter.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object AddressState -eq 'Preferred')
        if ($addresses.Count -eq 0) { continue }
        $route = @(Find-NetRoute -RemoteIPAddress $Settings.PortalIp -InterfaceIndex $adapter.InterfaceIndex -ErrorAction SilentlyContinue)
        foreach ($address in $addresses) {
            $ipv4 = ConvertTo-CampusIPv4 $address.IPAddress
            if (-not $ipv4) { continue }
            $number = ConvertTo-CampusIPv4Number $ipv4
            if ($number -lt $Settings.NetworkStart -or $number -gt $Settings.NetworkEnd) { continue }
            if ($route | Where-Object IPAddress -eq $address.IPAddress) {
                [pscustomobject]@{
                    IPAddress = $address.IPAddress
                    AdapterId = [guid]$adapter.InterfaceGuid
                    AdapterName = $adapter.Name
                }
                break
            }
        }
    })
    if ($candidates.Count -eq 0) { Stop-CampusOperation 'No active physical adapter has a campus IPv4 address and a route to the portal.' }
    if ($candidates.Count -gt 1) { Stop-CampusOperation 'Multiple physical campus adapters found. Disconnect the unused campus connection and retry.' }
    return $candidates[0]
}

function Get-CampusNetworkProfile([guid]$AdapterId) {
    try {
        if (-not ('CampusNet.WindowsNetworkProfile' -as [type])) {
            Add-Type -Path (Join-Path $PSScriptRoot 'WindowsNetworkProfile.cs') -ErrorAction Stop
        }
        $type = [type]::GetTypeFromCLSID([guid]'DCB00C01-570F-4A9B-8D69-199FDBA5723B')
        $manager = [Activator]::CreateInstance($type)
        $profiles = @(foreach ($connection in $manager.GetNetworkConnections()) {
            $profile = [CampusNet.WindowsNetworkProfile]::Read($connection)
            if ($profile -and $profile.AdapterId -eq $AdapterId -and $profile.NetworkId -ne [guid]::Empty) {
                $profile
            }
        })
    } catch {
        Stop-CampusOperation 'Cannot read the Windows network profile. Campus credentials were not sent.'
    }
    if ($profiles.Count -ne 1) {
        Stop-CampusOperation 'The campus adapter does not have one identifiable Windows network profile.'
    }
    return $profiles[0]
}

function Get-CampusNetworkBinding([string]$Path = (Join-Path $PSScriptRoot 'campus.network.json')) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Stop-CampusOperation 'No local network binding. Connect to the official campus network and run set-campus-network.ps1.'
    }
    try {
        $binding = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $adapterId = [guid]::ParseExact([string]$binding.AdapterId, 'D')
        $networkId = [guid]::ParseExact([string]$binding.NetworkId, 'D')
        if ($adapterId -eq [guid]::Empty -or $networkId -eq [guid]::Empty) { throw 'Empty network identifier.' }
    } catch {
        Stop-CampusOperation 'Invalid local network binding. Run set-campus-network.ps1 on the official campus network.'
    }
    return [pscustomobject]@{ AdapterId = $adapterId; NetworkId = $networkId }
}

function Assert-CampusNetwork($Campus, $Binding) {
    if ($Campus.AdapterId -ne $Binding.AdapterId) {
        Stop-CampusOperation 'The selected adapter does not match the saved campus adapter.'
    }
    $profile = Get-CampusNetworkProfile $Campus.AdapterId
    if ($profile.NetworkId -ne $Binding.NetworkId) {
        Stop-CampusOperation 'The active Windows network profile does not match the saved campus profile.'
    }
}

function Invoke-CampusHttp {
    param(
        [uri]$Uri,
        [string]$SourceIp,
        [System.Net.CookieContainer]$Cookies,
        [string]$Referer
    )
    $request = $null
    $response = $null
    $reader = $null
    try {
        if (-not ('CampusNet.SourceAddressBinding' -as [type])) {
            Add-Type -Path (Join-Path $PSScriptRoot 'SourceAddressBinding.cs') -ErrorAction Stop
        }
        $request = [System.Net.HttpWebRequest]::Create($Uri)
        $request.Proxy = $null
        $request.ServicePoint.BindIPEndPointDelegate = [CampusNet.SourceAddressBinding]::Create([System.Net.IPAddress]::Parse($SourceIp))
        $request.ConnectionGroupName = "CampusNet-$SourceIp"
        $request.KeepAlive = $false
        $request.AllowAutoRedirect = $false
        $request.Timeout = 10000
        $request.ReadWriteTimeout = 10000
        $request.UserAgent = 'Mozilla/5.0'
        if ($Cookies) { $request.CookieContainer = $Cookies }
        if ($Referer) { $request.Referer = $Referer }
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
        return [pscustomobject]@{ Status = [int]$response.StatusCode; Body = $reader.ReadToEnd() }
    } catch {
        # Exception messages may include the request URL and the portal credentials.
        Stop-CampusOperation 'HTTP request failed or timed out on the selected campus address.'
    } finally {
        if ($reader) { $reader.Dispose() }
        if ($response) { $response.Dispose() }
    }
}

function Test-CampusInternet([string]$SourceIp) {
    foreach ($probe in @(
        @{ Uri = 'http://www.msftconnecttest.com/connecttest.txt'; Body = 'Microsoft Connect Test' },
        @{ Uri = 'http://www.msftncsi.com/ncsi.txt'; Body = 'Microsoft NCSI' }
    )) {
        try {
            $result = Invoke-CampusHttp -Uri $probe.Uri -SourceIp $SourceIp
            if ($result.Status -eq 200 -and $result.Body.Trim() -ceq $probe.Body) { return $true }
        } catch { }
    }
    return $false
}

function ConvertFrom-CampusResponse([string]$Body) {
    $json = $Body.Trim()
    if ($json -match '(?s)^dr1003\s*\((?<json>.*)\)\s*;?\s*$') { $json = $Matches.json }
    try {
        $data = $json | ConvertFrom-Json -ErrorAction Stop
    } catch {
        Stop-CampusOperation 'The portal returned invalid JSON or JSONP.'
    }
    if ($data -isnot [pscustomobject] -or $null -eq $data.result) {
        Stop-CampusOperation 'The portal response has no result value.'
    }
    return $data
}

function New-CampusAuthUrl {
    param($Settings, [ValidateSet('login', 'logout')][string]$Action, [string]$SourceIp, [pscredential]$Credential)
    $account = ''
    $password = ''
    if ($Credential) {
        $account = $Credential.UserName
        $password = $Credential.GetNetworkCredential().Password
    }
    $fields = [ordered]@{
        c = 'Portal'
        a = $Action
        callback = 'dr1003'
        login_method = '1'
        user_account = $account
        user_password = $password
        wlan_user_ip = $SourceIp
        wlan_user_ipv6 = ''
        wlan_user_mac = '000000000000'
        wlan_ac_ip = $Settings.AccessControllerIp
        wlan_ac_name = ''
        jsVersion = '3.3.2'
        v = (Get-Random -Minimum 1000 -Maximum 99999)
    }
    $query = ($fields.GetEnumerator() | ForEach-Object { $_.Key + '=' + [uri]::EscapeDataString([string]$_.Value) }) -join '&'
    return "http://$($Settings.PortalIp):$($Settings.AuthPort)/eportal/?$query"
}

function Invoke-CampusAuth {
    param($Settings, $Campus, $Binding, [ValidateSet('login', 'logout')][string]$Action, [pscredential]$Credential)
    Assert-CampusNetwork $Campus $Binding
    $cookies = New-Object System.Net.CookieContainer
    $portalHome = "http://$($Settings.PortalIp)/"
    $session = Invoke-CampusHttp -Uri $portalHome -SourceIp $Campus.IPAddress -Cookies $cookies -Referer $portalHome
    if ($session.Status -ne 200) { Stop-CampusOperation 'The portal session request did not return HTTP 200.' }

    $current = Get-CampusInterface $Settings
    if ($current.IPAddress -ne $Campus.IPAddress) {
        Stop-CampusOperation 'The campus source IPv4 address changed during portal setup.'
    }
    Assert-CampusNetwork $current $Binding
    $url = New-CampusAuthUrl -Settings $Settings -Action $Action -SourceIp $current.IPAddress -Credential $Credential
    $response = Invoke-CampusHttp -Uri $url -SourceIp $current.IPAddress -Cookies $cookies -Referer $portalHome
    if ($response.Status -ne 200) { Stop-CampusOperation 'The portal authentication request did not return HTTP 200.' }
    return ConvertFrom-CampusResponse $response.Body
}

function Get-CampusCredential {
    try {
        $credential = Import-Clixml -LiteralPath (Join-Path $PSScriptRoot 'credentials.xml') -ErrorAction Stop
    } catch {
        Stop-CampusOperation 'Cannot load credentials. Run set-credentials.ps1 under this Windows user.'
    }
    if ($credential -isnot [pscredential]) {
        Stop-CampusOperation 'Invalid credential file. Run set-credentials.ps1 under this Windows user.'
    }
    return $credential
}

function Invoke-CampusLogin([int]$MaxAttempts, [int]$RetrySeconds, [switch]$ForceLogin) {
    try {
        $settings = Get-CampusConfiguration
        $binding = Get-CampusNetworkBinding
    } catch {
        Write-CampusLog "[FAIL] $(Get-CampusFailureReason $_)"
        return 1
    }
    $credential = $null
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            $campus = Get-CampusInterface $settings
            Assert-CampusNetwork $campus $binding
            if (-not $ForceLogin -and (Test-CampusInternet $campus.IPAddress)) {
                Write-CampusLog '[OK] Internet is already available from the campus address.'
                return 0
            }
            if (-not $credential) { $credential = Get-CampusCredential }
            $result = Invoke-CampusAuth -Settings $settings -Campus $campus -Binding $binding -Action login -Credential $credential
            Start-Sleep -Seconds 2
            if (Test-CampusInternet $campus.IPAddress) {
                Write-CampusLog '[OK] Internet access from the campus address verified.'
                return 0
            }
            if ([string]$result.result -ne '1') {
                Write-CampusLog '[FAIL] The portal rejected login and the campus Internet probe failed.'
                return 1
            }
            Stop-CampusOperation 'The portal accepted login, but the campus Internet probe failed.'
        } catch {
            Write-CampusLog "[WARN] Login attempt $attempt/$MaxAttempts failed: $(Get-CampusFailureReason $_)"
        }
        if ($attempt -lt $MaxAttempts) { Start-Sleep -Seconds $RetrySeconds }
    }
    Write-CampusLog '[FAIL] Login could not be verified.'
    return 1
}

function Invoke-CampusLogout {
    try {
        $settings = Get-CampusConfiguration
        $binding = Get-CampusNetworkBinding
        $campus = Get-CampusInterface $settings
        $result = Invoke-CampusAuth -Settings $settings -Campus $campus -Binding $binding -Action logout
        if ([string]$result.result -ne '1') { Stop-CampusOperation 'The portal rejected logout.' }
        Start-Sleep -Seconds 2
        if (Test-CampusInternet $campus.IPAddress) { Stop-CampusOperation 'The campus Internet probe still succeeds after logout.' }
        Write-CampusLog '[OK] The portal confirmed logout and the campus Internet probes did not succeed.'
        return 0
    } catch {
        Write-CampusLog "[FAIL] Logout could not be verified: $(Get-CampusFailureReason $_)"
        return 1
    }
}

function Invoke-CampusLocked([scriptblock]$Operation) {
    $mutex = New-Object System.Threading.Mutex($false, 'Local\CampusNetDrCOM')
    $held = $false
    try {
        try { $held = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) {
            # The process holding the mutex owns the log.
            Write-Host '[WARN] Another campus network operation is running.'
            return 2
        }
        return (& $Operation)
    } finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
