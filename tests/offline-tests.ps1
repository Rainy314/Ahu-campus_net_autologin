#Requires -Version 5.1
#Requires -PSEdition Desktop
param([switch]$SkipLoopback)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'campus-common.ps1')

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Assert-CampusError([scriptblock]$Action, [string]$Expected) {
    try { $null = & $Action } catch {
        Assert-True ((Get-CampusFailureReason $_) -like $Expected) "Expected failure matching '$Expected'."
        return
    }
    throw "Expected failure matching '$Expected'."
}

Get-ChildItem -LiteralPath $root -Filter '*.ps1' -File -Recurse | ForEach-Object {
    $tokens = $null
    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$parseErrors)
    Assert-True ($parseErrors.Count -eq 0) ('Cannot parse ' + $_.Name)
}

$configPath = [IO.Path]::GetTempFileName()
try {
    $testSettings = @{
        PortalIp = '192.0.2.5'
        AccessControllerIp = '198.51.100.6'
        AuthPort = 801
        CampusCidr = '192.0.2.0/24'
    }
    $testSettings | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8
    $settings = Get-CampusConfiguration $configPath
    Assert-True ($settings.AuthPort -eq 801) 'AuthPort was not loaded.'
    Assert-True ($settings.AuthProtocol -eq 'Legacy') 'Existing configuration lost its authentication protocol.'
    Assert-True ($settings.NetworkEnd - $settings.NetworkStart -eq 255) 'Incorrect IPv4 subnet calculation.'
    $testSettings.AuthProtocol = 'EPortalV4'
    $testSettings.AuthPort = 803
    $testSettings | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8
    $v4Settings = Get-CampusConfiguration $configPath
    Assert-True ($v4Settings.AuthProtocol -eq 'EPortalV4') 'ePortal 4 configuration was not loaded.'
    $testSettings.CampusCidr = '192.0.2.23/24'
    $testSettings | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8
    Assert-CampusError { Get-CampusConfiguration $configPath } '*start at the network address*'
    $testSettings.CampusCidr = '192.0.2.0/24'
    $testSettings.PortalIp = '127.1'
    $testSettings | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8
    Assert-CampusError { Get-CampusConfiguration $configPath } '*Set PortalIp*'
    Assert-CampusError { Get-CampusConfiguration (Join-Path $root 'campus.config.example.json') } '*Set PortalIp*'
} finally {
    Remove-Item -LiteralPath $configPath -Force -ErrorAction SilentlyContinue
}

$sampleCredential = [pscredential]::new('sample+id@carrier', (ConvertTo-SecureString 'demo& =?' -AsPlainText -Force))
$authUrl = New-CampusAuthUrl -Settings $settings -Action login -SourceIp '192.0.2.7' -Credential $sampleCredential
Assert-True ($authUrl -match 'user_account=sample%2Bid%40carrier') 'Account values were not encoded.'
Assert-True ($authUrl -match 'user_password=demo%26%20%3D%3F') 'Password values were not encoded.'
Assert-True ($authUrl -match 'wlan_ac_ip=198\.51\.100\.6') 'Controller value did not come from settings.'
Assert-True ((ConvertFrom-CampusResponse '{"result":1}').result -eq 1) 'Could not parse JSON.'
Assert-True ((ConvertFrom-CampusResponse "dr1003(`n{""result"":0}`n);").result -eq 0) 'Could not parse multi-line JSONP.'
Assert-CampusError { ConvertFrom-CampusResponse 'other({"result":1})' } '*invalid JSON or JSONP*'
Assert-CampusError { ConvertFrom-CampusResponse '{"message":"missing"}' } '*no result value*'

$portalPage = [pscustomobject]@{
    program_index = 'sample-program'; page_index = 'sample-page'; no_filter_accandpwd = '1'
    enable_r3 = 0; ac_logout = '1'; register_mode = '1'
}
$v4Url = New-CampusV4AuthUrl -Settings $v4Settings -Action login -SourceIp '192.0.2.7' -Page $portalPage -Credential $sampleCredential
Assert-True ($v4Url -like 'http://192.0.2.5:803/eportal/portal/login?callback=130546474744&*') 'Incorrect ePortal 4 login endpoint or callback.'
Assert-True ($v4Url -match 'user_account=1445310314300f1b3c451b1c2630391f14193d072d2f3e4a&') 'ePortal 4 account was not encoded like the browser.'
Assert-True ($v4Url -match 'user_password=2d302103150e2e1027234f4a&') 'ePortal 4 password was not encoded like the browser.'
Assert-True ($v4Url -match 'wlan_user_ip=464e45594759455940&' -and
    $v4Url -match 'program_index=04161a071b125a0705181005161a&' -and
    $v4Url -match 'page_index=04161a071b125a07161012&' -and $v4Url -match '&encrypt=1&') 'Missing ePortal 4 request parameters.'
$v4Logout = New-CampusV4AuthUrl -Settings $v4Settings -Action logout -SourceIp '192.0.2.7' -Page $portalPage
Assert-True ($v4Logout -like 'http://192.0.2.5:803/eportal/portal/logout?*' -and
    $v4Logout -match 'user_password=464544&' -and $v4Logout -match 'ac_logout=46&register_mode=46&') 'The ePortal 4 logout should use the placeholder and settings from the portal.'

$testBinding = [pscustomobject]@{
    AdapterId = [guid]'11111111-1111-4111-8111-111111111111'
    NetworkId = [guid]'22222222-2222-4222-8222-222222222222'
}
$otherAdapterId = [guid]'33333333-3333-4333-8333-333333333333'
$otherNetworkId = [guid]'44444444-4444-4444-8444-444444444444'
$bindingPath = [IO.Path]::GetTempFileName()
try {
    @{
        AdapterId = $testBinding.AdapterId.ToString('D')
        NetworkId = $testBinding.NetworkId.ToString('D')
    } | ConvertTo-Json | Set-Content -LiteralPath $bindingPath -Encoding UTF8
    $loaded = Get-CampusNetworkBinding $bindingPath
    Assert-True ($loaded.AdapterId -eq $testBinding.AdapterId -and $loaded.NetworkId -eq $testBinding.NetworkId) 'Binding could not be loaded.'
    '{}' | Set-Content -LiteralPath $bindingPath -Encoding UTF8
    Assert-CampusError { Get-CampusNetworkBinding $bindingPath } '*Invalid local network binding*'
} finally {
    Remove-Item -LiteralPath $bindingPath -Force -ErrorAction SilentlyContinue
}
Assert-CampusError { Get-CampusNetworkBinding $bindingPath } '*No local network binding*'

& {
    function Get-NetAdapter($ErrorAction, [switch]$Physical) {
        if (-not $Physical) { throw 'Expected a physical adapter query.' }
        [pscustomobject]@{ InterfaceIndex = 10; Status = 'Up'; InterfaceGuid = $testBinding.AdapterId; Name = 'Test adapter' }
        [pscustomobject]@{ InterfaceIndex = 20; Status = 'Down'; InterfaceGuid = $otherAdapterId; Name = 'Test adapter 2' }
        [pscustomobject]@{ InterfaceIndex = 30; Status = 'Up'; InterfaceGuid = $otherAdapterId; Name = 'Test adapter 3' }
    }
    function Get-NetIPAddress($InterfaceIndex, $AddressFamily, $ErrorAction) {
        [pscustomobject]@{ IPAddress = '192.0.2.7'; AddressState = 'Deprecated' }
        [pscustomobject]@{ IPAddress = "192.0.2.$InterfaceIndex"; AddressState = 'Preferred' }
    }
    function Find-NetRoute($RemoteIPAddress, $InterfaceIndex, $ErrorAction) {
        if ($InterfaceIndex -eq 10) { [pscustomobject]@{ IPAddress = '192.0.2.10' } }
    }
    $campus = Get-CampusInterface $settings
    Assert-True ($campus.IPAddress -eq '192.0.2.10' -and $campus.AdapterId -eq $testBinding.AdapterId) 'Incorrect adapter selected.'

    function Find-NetRoute($RemoteIPAddress, $InterfaceIndex, $ErrorAction) {
        [pscustomobject]@{ IPAddress = "192.0.2.$InterfaceIndex" }
    }
    Assert-CampusError { Get-CampusInterface $settings } '*Multiple physical campus adapters*'
}

& {
    $flow = @{ Settings = $settings; Probe = $true; AuthCalls = 0; CredentialCalls = 0; PortalResult = 1; NetworkId = $testBinding.NetworkId }
    function Get-CampusConfiguration { return $flow.Settings }
    function Get-CampusNetworkBinding { return $testBinding }
    function Get-CampusInterface { return [pscustomobject]@{ IPAddress = '192.0.2.10'; AdapterId = $testBinding.AdapterId } }
    function Get-CampusNetworkProfile($AdapterId) { return [pscustomobject]@{ NetworkId = $flow.NetworkId; Name = 'Same network name' } }
    function Test-CampusInternet($SourceIp) {
        Assert-True ($SourceIp -eq '192.0.2.10') 'Probe did not use the chosen source address.'
        return $flow.Probe
    }
    function Get-CampusCredential { $flow.CredentialCalls++; return $sampleCredential }
    function Invoke-CampusAuth($Settings, $Action, $Campus, $Binding, $Credential) {
        Assert-True ($Campus.IPAddress -eq '192.0.2.10') 'Authentication did not use the chosen source address.'
        Assert-True ($Binding.NetworkId -eq $testBinding.NetworkId) 'Authentication did not receive the local binding.'
        Assert-True (($Action -eq 'login') -eq ($null -ne $Credential)) 'Unexpected credential handling.'
        $flow.AuthCalls++
        return [pscustomobject]@{ result = $flow.PortalResult; ret_code = $flow.PortalCode; msg = $flow.PortalMessage }
    }
    function Start-Sleep($Seconds) {}
    function Write-CampusLog($Message) {}

    $flow.NetworkId = $otherNetworkId
    Assert-True ((Invoke-CampusLogin 2 1 -ForceLogin) -eq 1 -and $flow.AuthCalls -eq 0 -and $flow.CredentialCalls -eq 0) 'A different Windows profile with the same name reached authentication or the credential store.'
    $flow.NetworkId = $testBinding.NetworkId
    Assert-True ((Invoke-CampusLogin 2 1) -eq 0 -and $flow.AuthCalls -eq 0 -and $flow.CredentialCalls -eq 0) 'Already-online check failed.'
    Assert-True ((Invoke-CampusLogin 2 1 -ForceLogin) -eq 0 -and $flow.AuthCalls -eq 1) 'ForceLogin did not authenticate.'
    $flow.Probe = $false
    $flow.PortalResult = 0
    Assert-True ((Invoke-CampusLogin 2 1) -eq 1 -and $flow.AuthCalls -eq 2) 'Portal rejection did not stop login retries.'
    $flow.PortalResult = 1
    Assert-True ((Invoke-CampusLogin 2 1) -eq 1 -and $flow.AuthCalls -eq 4) 'An unverified login did not retry.'
    Assert-True ((Invoke-CampusLogout) -eq 0) 'Confirmed logout failed.'
    $flow.Probe = $true
    Assert-True ((Invoke-CampusLogout) -eq 1) 'Logout succeeded while the bound connection could reach the Internet.'

    $flow.Settings = $v4Settings
    $flow.PortalResult = 0
    $flow.PortalCode = 2
    $flow.PortalMessage = [regex]::Unescape('\u7ec8\u7aefIP\u5df2\u5728\u7ebf\uFF01')
    $calls = $flow.AuthCalls
    Assert-True ((Invoke-CampusLogin 1 1) -eq 0 -and $flow.AuthCalls -eq ($calls + 1)) 'ePortal 4 did not verify the campus session itself.'
    $flow.PortalMessage = 'Login rejected'
    Assert-True ((Invoke-CampusLogin 1 1) -eq 1) 'Internet access masked an ePortal 4 login rejection.'
}

& {
    $state = @{ Calls = 0; NetworkId = $testBinding.NetworkId }
    $adapter = [pscustomobject]@{ IPAddress = '192.0.2.10'; AdapterId = $testBinding.AdapterId }
    function Get-CampusInterface { return $adapter }
    function Get-CampusNetworkProfile($AdapterId) { return [pscustomobject]@{ NetworkId = $state.NetworkId; Name = 'Same network name' } }
    function Invoke-CampusHttp($Uri, $SourceIp, $Cookies, $Referer) {
        $state.Calls++
        if ($state.Calls -eq 1) {
            Assert-True ([uri]$Uri -eq [uri]'http://192.0.2.5/') 'The session request should contain no credentials.'
            $state.NetworkId = $otherNetworkId
        }
        return [pscustomobject]@{ Status = 200 }
    }

    Assert-CampusError { Assert-CampusNetwork ([pscustomobject]@{ AdapterId = $otherAdapterId }) $testBinding } '*does not match the saved campus adapter*'
    Assert-CampusError { Invoke-CampusAuth -Settings $settings -Campus $adapter -Binding $testBinding -Action login -Credential $sampleCredential } '*does not match the saved campus profile*'
    Assert-True ($state.Calls -eq 1) 'Credentials could have been sent after the network changed during portal setup.'
}

Add-Type -Path (Join-Path $root 'SourceAddressBinding.cs')
$binder = [CampusNet.SourceAddressBinding]::Create([ipaddress]'127.0.0.1')
$local = $binder.Invoke($null, [System.Net.IPEndPoint]::new([ipaddress]'127.0.0.1', 80), 0)
Assert-True ($local.Address.ToString() -eq '127.0.0.1' -and $local.Port -eq 0) 'Source binder returned an unexpected endpoint.'

if (-not $SkipLoopback) {
    $server = Start-Job -ScriptBlock {
        $ErrorActionPreference = 'Stop'
        $listener = [System.Net.Sockets.TcpListener]::new([ipaddress]'127.0.0.1', 0)
        $listener.Start()
        try {
            $listener.LocalEndpoint.Port
            foreach ($index in 1..3) {
                $client = $listener.AcceptTcpClient()
                try {
                    $client.ReceiveTimeout = 5000
                    $stream = $client.GetStream()
                    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::ASCII, $false, 1024, $true)
                    try {
                        $requestLine = $reader.ReadLine()
                        $headers = @{}
                        while ($line = $reader.ReadLine()) {
                            $name, $value = $line -split ':', 2
                            $headers[$name] = $value.Trim()
                        }
                        if ($client.Client.RemoteEndPoint.Address.ToString() -ne '127.0.0.1') { throw 'Unexpected source address.' }
                        $status = '200 OK'
                        $extra = ''
                        $body = 'Synthetic reply'
                        switch -Regex ($requestLine) {
                            '^GET /seed ' { $extra = "Set-Cookie: session=test-value; Path=/`r`n" }
                            '^GET /cookie ' { if ($headers.Cookie -ne 'session=test-value') { throw 'Missing session cookie.' } }
                            '^GET /redirect ' { $status = '302 Found'; $extra = "Location: /target`r`n" }
                            default { throw 'Unexpected loopback request.' }
                        }
                        $response = "HTTP/1.1 $status`r`n${extra}Content-Length: $($body.Length)`r`nConnection: close`r`n`r`n$body"
                        $bytes = [Text.Encoding]::ASCII.GetBytes($response)
                        $stream.Write($bytes, 0, $bytes.Length)
                    } finally { $reader.Dispose() }
                } finally { $client.Dispose() }
            }
        } finally { $listener.Stop() }
    }
    try {
        $port = $null
        for ($attempt = 0; $attempt -lt 50 -and -not $port; $attempt++) {
            $port = Receive-Job -Job $server -ErrorAction Stop
            if (-not $port) { Start-Sleep -Milliseconds 100 }
        }
        Assert-True ($null -ne $port) 'Could not start the synthetic HTTP listener.'
        $origin = "http://127.0.0.1:$port"
        Assert-CampusError { Invoke-CampusHttp -Uri "$origin/seed" -SourceIp '192.0.2.254' } 'HTTP request failed*'
        $cookies = New-Object System.Net.CookieContainer
        $reply = Invoke-CampusHttp -Uri "$origin/seed" -SourceIp '127.0.0.1' -Cookies $cookies
        Assert-True ($reply.Status -eq 200 -and $reply.Body -eq 'Synthetic reply') 'Bound HTTP request failed.'
        $reply = Invoke-CampusHttp -Uri "$origin/cookie" -SourceIp '127.0.0.1' -Cookies $cookies
        Assert-True ($reply.Status -eq 200) 'Cookie was not returned to the synthetic server.'
        $reply = Invoke-CampusHttp -Uri "$origin/redirect" -SourceIp '127.0.0.1' -Cookies $cookies
        Assert-True ($reply.Status -eq 302) 'HTTP redirects must not be followed.'
        $null = Wait-Job -Job $server -Timeout 5
        $null = Receive-Job -Job $server -ErrorAction Stop
        Assert-True ($server.State -eq 'Completed') 'Synthetic HTTP server did not complete.'
    } finally {
        Remove-Job -Job $server -Force -ErrorAction SilentlyContinue
    }
}

Write-Host 'Offline campus network tests passed.'
