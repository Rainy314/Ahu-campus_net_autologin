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

& {
    # Independent inverse of the browser wire format. Keep generated values out of assertion messages.
    function Read-TestField($Query, $Name) {
        $hex = $Query[$Name]
        $bytes = for ($i = 0; $i -lt $hex.Length; $i += 2) {
            [Convert]::ToByte($hex.Substring($i, 2), 16) -bxor 119
        }
        return [Text.Encoding]::UTF8.GetString([byte[]]$bytes)
    }
    Add-Type -AssemblyName System.Web
    $random = [Random]::new(314)
    $alphabet = 'abcXYZ1234%&+ =?@#/' + [char]0x4e2d + [char]0x6587
    foreach ($case in 1..64) {
        $value = -join (1..$random.Next(1,40) | ForEach-Object { $alphabet[$random.Next($alphabet.Length)] })
        $id = 'sample' + $value + '@example'
        $secret = ConvertTo-SecureString $value -AsPlainText -Force
        $cred = [pscredential]::new($id, $secret)
        $ip = '192.0.2.' + $random.Next(1,255)
        $legacy = [uri](New-CampusAuthUrl $settings login $ip $cred)
        $plain = [Web.HttpUtility]::ParseQueryString($legacy.Query)
        Assert-True ($plain['user_account'] -ceq $id -and $plain['user_password'] -ceq $value) "Legacy round trip $case"
        foreach ($mode in '0','1') {
            $portalPage.no_filter_accandpwd = $mode
            $uri = [uri](New-CampusV4AuthUrl $v4Settings login $ip $portalPage $cred)
            $query = [Web.HttpUtility]::ParseQueryString($uri.Query)
            Assert-True ($uri.Host -eq $v4Settings.PortalIp -and $uri.Port -eq $v4Settings.AuthPort -and
                (Read-TestField $query 'wlan_user_ip') -eq $ip) "Endpoint invariant $case"
            foreach ($name in 'user_account','user_password') {
                $decoded = Read-TestField $query $name
                if ($mode -eq '1') { $decoded = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($decoded)) }
                $expected = if ($name -eq 'user_account') { $id } else { $value }
                Assert-True ($decoded -ceq $expected) "ePortal 4 field round trip $case"
            }
            $logout = [uri](New-CampusV4AuthUrl $v4Settings logout $ip $portalPage $cred)
            $params = [Web.HttpUtility]::ParseQueryString($logout.Query)
            Assert-True ($params['user_account'] -ceq '130514181a' -and $params['user_password'] -ceq '464544') "Logout isolation $case"
        }
    }
    try { throw 'DO_NOT_LOG_TEST_SECRET' } catch {
        Assert-True ((Get-CampusFailureReason $_) -notlike '*DO_NOT_LOG*') 'Exception details leaked into the log.'
    }
}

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
    $selection = @{ Second = $false; State = 4; Skip = $false; Address = '192.0.2.10'; Index = 10 }
    function Get-CimInstance($Namespace, $ClassName, $Filter, $ErrorAction) {
        Assert-True ($ClassName -eq 'MSFT_NetAdapter' -and $Filter -match 'HardwareInterface=TRUE' -and
            $Filter -match 'Virtual=FALSE' -and $Filter -match 'InterfaceOperationalStatus=1') 'Adapter filter must reject TUN and disconnected hardware.'
        [pscustomobject]@{ InterfaceIndex = 10; InterfaceGuid = $testBinding.AdapterId; Name = 'Test adapter' }
        [pscustomobject]@{ InterfaceIndex = 30; InterfaceGuid = $otherAdapterId; Name = 'Other adapter' }
    }
    function Invoke-CimMethod($Namespace, $ClassName, $MethodName, $Arguments, $ErrorAction) {
        Assert-True ($MethodName -eq 'Find' -and $Arguments.RemoteIPAddress -eq $settings.PortalIp) 'Wrong portal route lookup.'
        if ($Arguments.InterfaceIndex -eq 30 -and -not $selection.Second) { return }
        $address = [pscustomobject]@{
            InterfaceIndex = $Arguments.InterfaceIndex; AddressFamily = 2; IPAddress = $selection.Address
            AddressState = $selection.State; SkipAsSource = $selection.Skip
        }
        if ($Arguments.InterfaceIndex -eq 10) { $address.InterfaceIndex = $selection.Index }
        return [pscustomobject]@{ ReturnValue = 0; CmdletOutput = @($address, [pscustomobject]@{ DestinationPrefix = '0.0.0.0/0' }) }
    }
    $campus = Get-CampusInterface $settings
    Assert-True ($campus.IPAddress -eq '192.0.2.10' -and $campus.AdapterId -eq $testBinding.AdapterId) 'Incorrect adapter selected.'
    foreach ($key in 'State','Skip','Address','Index') {
        $original = $selection[$key]
        $bad = @{ State = @(0,1,2,3); Skip = @($true); Address = @('198.18.0.1','10.1.2.3','169.254.1.5','192.0.3.1'); Index = @(14,52) }
        foreach ($value in $bad[$key]) {
            $selection[$key] = $value
            Assert-CampusError { Get-CampusInterface $settings } '*No active physical*'
        }
        $selection[$key] = $original
    }
    $selection.Second = $true
    Assert-CampusError { Get-CampusInterface $settings } '*Multiple physical campus adapters*'
}

& {
    $flow = @{ Settings = $settings; Probe = $true; AuthCalls = 0; CredentialCalls = 0; PortalResult = 1; NetworkId = $testBinding.NetworkId }
    function Get-CampusConfiguration { return $flow.Settings }
    function Get-CampusNetworkBinding { return $testBinding }
    function Get-CampusInterface { return [pscustomobject]@{ IPAddress = '192.0.2.10'; AdapterId = $testBinding.AdapterId } }
    function Get-CampusNetworkProfile($AdapterId) { return [pscustomobject]@{ NetworkId = $flow.NetworkId; Name = 'Same network name' } }
    function Get-CampusConnectivity($SourceIp) {
        Assert-True ($SourceIp -eq '192.0.2.10') 'Probe did not use the chosen source address.'
        if ($flow.State) { return $flow.State }
        if ($flow.Probe) { return 'Online' }
        return 'Captive'
    }
    function Get-CampusCredential { $flow.CredentialCalls++; return $sampleCredential }
    function Invoke-CampusAuth($Settings, $Action, $Campus, $Binding, $Credential) {
        Assert-True ($Campus.IPAddress -eq '192.0.2.10') 'Authentication did not use the chosen source address.'
        Assert-True ($Binding.NetworkId -eq $testBinding.NetworkId) 'Authentication did not receive the local binding.'
        Assert-True (($Action -eq 'login') -eq ($null -ne $Credential)) 'Unexpected credential handling.'
        $flow.AuthCalls++
        return [pscustomobject]@{ result = $flow.PortalResult; ret_code = $flow.PortalCode; msg = $flow.PortalMessage }
    }
    function Start-Sleep($Seconds, $Milliseconds) {}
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
    # Exhaustive bounded model: protocol x response x probe. A missing reply proves nothing.
    $flow.PortalCode = 0
    foreach ($config in $settings,$v4Settings) {
        $flow.Settings = $config
        foreach ($reply in 0,1,'ok','error') {
            $flow.PortalResult = $reply
            $accepted = [string]$reply -in '1','ok'
            foreach ($state in 'Online','Captive','Unknown') {
                $flow.State = $state
                $success = (Invoke-CampusLogout) -eq 0
                Assert-True ($success -eq ($accepted -and $state -eq 'Captive')) "Logout invariant failed for $reply / $state"
                $success = (Invoke-CampusLogin 1 1 -ForceLogin) -eq 0
                $allowed = $state -eq 'Online' -and ($accepted -or $config.AuthProtocol -eq 'Legacy')
                Assert-True ($success -eq $allowed) "Login invariant failed for $reply / $state"
            }
        }
    }
    $flow.PortalResult = 1
    $flow.State = 'Unknown'
    $before = $flow.AuthCalls
    Assert-True ((Invoke-CampusLogin 3 1) -eq 1 -and $flow.AuthCalls -eq $before + 1) 'A slow probe caused duplicate credential submissions.'
    $flow.State = 'Online'
    $flow.PortalResult = 1
    $change = @{ Count = 0 }
    function Get-CampusInterface {
        $change.Count++
        $ip = if ($change.Count -eq 1) { '192.0.2.10' } else { '192.0.2.20' }
        return [pscustomobject]@{ IPAddress = $ip; AdapterId = $testBinding.AdapterId }
    }
    Assert-True ((Invoke-CampusLogin 1 1) -eq 1) 'A changed campus IP was incorrectly reported as an authenticated connection.'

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

& {
    $adapter = [pscustomobject]@{ IPAddress = '192.0.2.10'; AdapterId = $testBinding.AdapterId }
    $scenario = @{ Calls = 0 }
    function Get-CampusNetworkProfile { return $testBinding }
    function Get-CampusInterface { return [pscustomobject]@{ IPAddress = '192.0.2.11'; AdapterId = $adapter.AdapterId } }
    function Invoke-CampusHttp($Uri, $SourceIp, $Cookies, $Referer) {
        $scenario.Calls++
        return [pscustomobject]@{ Status = 200; Body = 'dr1003({"code":1,"data":{"login_method":1,"page_index":"p","program_index":"s"}})' }
    }
    foreach ($operationName in 'login','logout') {
        $scenario.Calls = 0
        Assert-CampusError { Invoke-CampusAuth $v4Settings $adapter $testBinding $operationName $sampleCredential } '*changed during*'
        Assert-True ($scenario.Calls -eq 2) 'The operation continued after an address change during configuration.'
    }
}

& {
    $cases = @{
        Exact = @{ Status = 200; Body = 'Microsoft Connect Test' }
        Other = @{ Status = 200; Body = 'Microsoft NCSI' }
        Html = @{ Status = 200; Body = '<html>Dr.COMWebLoginID_0.htm</html>' }
        Wrong = @{ Status = 200; Body = 'Unexpected page' }
        Redirect = @{ Status = 302; Body = 'Microsoft Connect Test'; Location = 'http://192.0.2.5/' }
        Unrelated = @{ Status = 302; Body = ''; Location = 'https://example.org/' }
        Timeout = $null
    }
    function Invoke-CampusHttp($Uri, $SourceIp, $TimeoutMs) {
        $kind = if ($Uri -like '*connecttest.txt') { $first } else { $second }
        if ($kind -eq 'Timeout') { throw 'Synthetic timeout' }
        return $cases[$kind]
    }
    foreach ($first in $cases.Keys) {
        foreach ($second in $cases.Keys) {
            $expected = 'Unknown'
            if ($first -in 'Redirect','Html' -or $second -in 'Redirect','Html') { $expected = 'Captive' }
            if ($first -eq 'Exact' -or $second -eq 'Other') { $expected = 'Online' }
            Assert-True ((Get-CampusConnectivity '192.0.2.10' '192.0.2.5') -eq $expected) "Wrong probe result: $first / $second"
        }
    }
}

& {
    $ip = '192.0.2.10'
    $mac = 'AABBCCDDEEFF'
    $row = @{ip=$ip;mac='aa:bb:cc:dd:ee:ff';sessionId='test+1'}
    $other = @{ip='192.0.2.11';mac='AA-BB-CC-DD-EE-00';sessionId='test2'}
    foreach ($address in $ip,$other.ip) {
        foreach ($device in $row.mac,$other.mac,'','000000000000') {
            foreach ($key in $row.sessionId,$other.sessionId,' ',$null) {
                $candidate = @{ip=$address;mac=$device;sessionId=$key}
                foreach ($extra in $other,$row) {
                    $rows = @($candidate,$extra)
                    $ok = ($address -eq $ip -and $device -eq $row.mac -and $key -eq $row.sessionId -and $extra -eq $other) -or
                        ($address -ne $ip -and $extra -eq $row -and $key -ne $row.sessionId)
                    if ($ok) {
                        Assert-True ((Get-CampusSessionId $rows $ip $mac) -ceq $row.sessionId) 'Selected the wrong device.'
                    } else {
                        Assert-CampusError { Get-CampusSessionId $rows $ip $mac } 'Self-service*'
                    }
                }
            }
        }
    }
    $config = @{AuthProtocol='EPortalV4';SelfServiceLogout=$true;SelfServiceUrl='http://172.16.0.5:8080/Self'}
    $adapter = @{IPAddress=$ip;AdapterId=$testBinding.AdapterId}
    $scenario = @{}
    function Get-CampusMac { return $mac }
    function Get-CampusCredential { $scenario.Reads++; return [pscredential]::new('sample@carrier',$sampleCredential.Password) }
    function Assert-CampusConnection { if ($scenario.Changed) { Stop-CampusOperation 'Network changed' } }
    function Write-CampusLog($Message) {}
    function Invoke-CampusHttp($Uri,$SourceIp,$Cookies,$Referer,$Form) {
        Assert-True ($SourceIp -eq $ip -and $Uri.StartsWith($config.SelfServiceUrl + '/')) 'Unexpected self-service destination.'
        $response = @{Status=200;Body=''}
        switch (([uri]$Uri).AbsolutePath) {
            '/Self/login/' {
                $response.Body = 'class="form-group hide" id="randomDiv" var md5 = true; name="checkcode" value="100"'
                if ($case -eq 'captcha') { $response.Body = $response.Body.Replace(' hide','') }
            }
            '/Self/login/randomCode' {}
            '/Self/login/verify' {
                Assert-True ($Form.account -ceq 'sample' -and $Form.password -cmatch '^[0-9a-f]{32}$') 'Unexpected login form.'
                $response.Status=302
                $response.Location='/Self/dashboard'
                if ($case -eq 'redirect') { $response.Location='http://example.org/Self/dashboard' }
            }
            '/Self/dashboard' {
                $response.Body='{"userName":"sample"}'
                if ($case -eq 'account') { $response.Body='{"userName":"other"}' }
            }
            '/Self/dashboard/refreshaccount' {}
            '/Self/dashboard/getOnlineList' {
                $response.Body=ConvertTo-Json -InputObject @($row,$other)
                if ($case -eq 'empty') { $response.Body='[]' }
                if ($case -eq 'changed') { $scenario.Changed=$true }
            }
            '/Self/dashboard/tooffline' {
                $scenario.Actions++
                Assert-True ($Uri.EndsWith('?sessionid=test%2B1')) 'Session ID was not escaped.'
                $response.Body='{"success":true}'
                if ($case -eq 'false') { $response.Body='{"success":"false"}' }
            }
            '/Self/login/logout' { $scenario.Closed++ }
            default { throw 'Unexpected request' }
        }
        return $response
    }
    foreach ($case in 'captcha','redirect','account','empty','changed','false','ok') {
        $scenario = @{Reads=0;Actions=0;Closed=0}
        if ($case -eq 'ok') { Invoke-CampusSelfLogout $config $adapter $testBinding }
        else {
            $expected = if ($case -eq 'changed') { 'Network changed' } else { '*service*' }
            Assert-CampusError { Invoke-CampusSelfLogout $config $adapter $testBinding } $expected
        }
        Assert-True ($scenario.Actions -eq [int]($case -in 'false','ok')) "Wrong action count for $case"
        Assert-True ($scenario.Reads -eq [int]($case -ne 'captcha')) "Unexpected credential read for $case"
        Assert-True ($scenario.Closed -eq [int]($case -notin 'changed','captcha')) "Unexpected sign-out for $case"
    }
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
            foreach ($index in 1..4) {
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
                            '^POST /form ' {
                                if ($headers['Content-Type'] -ne 'application/x-www-form-urlencoded') { throw 'Unexpected form type.' }
                                $buffer = New-Object char[] ([int]$headers['Content-Length'])
                                $null = $reader.ReadBlock($buffer,0,$buffer.Length)
                                if (($buffer -join '') -cne 'field=one%2Btwo%20%26%3D') { throw 'Unexpected form body.' }
                            }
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
        $reply = Invoke-CampusHttp -Uri "$origin/form" -SourceIp '127.0.0.1' -Form @{field='one+two &='}
        Assert-True ($reply.Status -eq 200) 'Form POST failed.'
        $null = Wait-Job -Job $server -Timeout 5
        $null = Receive-Job -Job $server -ErrorAction Stop
        Assert-True ($server.State -eq 'Completed') 'Synthetic HTTP server did not complete.'
    } finally {
        Remove-Job -Job $server -Force -ErrorAction SilentlyContinue
    }
}

Write-Host 'Offline campus network tests passed.'
