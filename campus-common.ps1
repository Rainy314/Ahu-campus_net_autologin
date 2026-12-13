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
    $authProtocol = 'Legacy'
    if ($settings.PSObject.Properties['AuthProtocol']) { $authProtocol = [string]$settings.AuthProtocol }
    if ($authProtocol -notin @('Legacy', 'EPortalV4')) {
        Stop-CampusOperation 'AuthProtocol must be Legacy or EPortalV4.'
    }
    $helpUrl = $null
    if ($settings.SelfServiceUrl -and [uri]::TryCreate([string]$settings.SelfServiceUrl, 'Absolute', [ref]$helpUrl)) {
        if ($helpUrl.Scheme -notin 'http','https' -or $helpUrl.UserInfo) { $helpUrl = $null }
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
        AuthProtocol = $authProtocol
        SelfServiceUrl = $helpUrl.AbsoluteUri
        SelfServiceLogout = $settings.SelfServiceLogout -is [bool] -and $settings.SelfServiceLogout
        NetworkStart = $networkStart
        NetworkEnd = $networkStart + $blockSize - 1
    }
}

function Get-CampusInterface($Settings) {
    # MSFT_NetRoute.Find returns the selected source and its state in one lookup.
    $namespace = 'root/StandardCimv2'
    $adapters = Get-CimInstance -Namespace $namespace -ClassName MSFT_NetAdapter -ErrorAction Stop -Filter (
        'HardwareInterface=TRUE AND Virtual=FALSE AND InterfaceOperationalStatus=1')
    $candidates = @(foreach ($adapter in $adapters) {
        $routeArgs = @{ RemoteIPAddress = $Settings.PortalIp; InterfaceIndex = [uint32]$adapter.InterfaceIndex }
        $route = Invoke-CimMethod -Namespace $namespace -ClassName MSFT_NetRoute -MethodName Find -Arguments $routeArgs -ErrorAction SilentlyContinue
        if ($route.ReturnValue -ne 0) { continue }
        foreach ($address in $route.CmdletOutput) {
            # AF_INET = 2, IpDadStatePreferred = 4.
            if ($address.InterfaceIndex -ne $adapter.InterfaceIndex -or $address.AddressFamily -ne 2 -or
                $address.AddressState -ne 4 -or $address.SkipAsSource -ne $false) { continue }
            $ipv4 = ConvertTo-CampusIPv4 $address.IPAddress
            if (-not $ipv4) { continue }
            $number = ConvertTo-CampusIPv4Number $ipv4
            if ($number -lt $Settings.NetworkStart -or $number -gt $Settings.NetworkEnd) { continue }
            [pscustomobject]@{
                IPAddress = $address.IPAddress
                AdapterId = [guid]$adapter.InterfaceGuid
                AdapterName = $adapter.Name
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
        [string]$Referer,
        [int]$TimeoutMs = 10000,
        [System.Collections.IDictionary]$Form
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
        $request.Timeout = $TimeoutMs
        $request.ReadWriteTimeout = $TimeoutMs
        $request.UserAgent = 'Mozilla/5.0'
        if ($Cookies) { $request.CookieContainer = $Cookies }
        if ($Referer) { $request.Referer = $Referer }
        if ($null -ne $Form) {
            $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-CampusQuery $Form))
            $request.Method = 'POST'
            $request.ContentType = 'application/x-www-form-urlencoded'
            $request.ContentLength = $bytes.Length
            $stream = $request.GetRequestStream()
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        }
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
        return [pscustomobject]@{
            Status = [int]$response.StatusCode
            Body = $reader.ReadToEnd()
            Location = $response.Headers['Location']
        }
    } catch {
        # Exception messages may include the request URL and the portal credentials.
        $cause = $_.Exception.GetBaseException()
        if ($cause -is [System.Net.WebException] -and $cause.Response -is [System.Net.HttpWebResponse]) {
            $response = $cause.Response
            Stop-CampusOperation ("The server returned HTTP {0}." -f [int]$response.StatusCode)
        }
        Stop-CampusOperation 'HTTP request failed or timed out on the selected campus address.'
    } finally {
        if ($reader) { $reader.Dispose() }
        if ($response) { $response.Dispose() }
    }
}

function Get-CampusConnectivity([string]$SourceIp, [string]$PortalIp) {
    $state = 'Unknown'
    foreach ($probe in @(
        @{ Uri = 'http://www.msftconnecttest.com/connecttest.txt'; Body = 'Microsoft Connect Test' },
        @{ Uri = 'http://www.msftncsi.com/ncsi.txt'; Body = 'Microsoft NCSI' }
    )) {
        try {
            $result = Invoke-CampusHttp -Uri $probe.Uri -SourceIp $SourceIp -TimeoutMs 2500
            if ($result.Status -eq 200 -and $result.Body.Trim() -ceq $probe.Body) { return 'Online' }
            $redirect = $null
            if (($result.Status -in 301, 302, 303, 307, 308 -and $PortalIp -and
                [uri]::TryCreate($result.Location, 'Absolute', [ref]$redirect) -and $redirect.Host -eq $PortalIp) -or
                ($result.Status -eq 200 -and $result.Body -match 'Dr[.]COMWebLoginID_|/eportal/')) { $state = 'Captive' }
        } catch { }
    }
    return $state
}

function ConvertFrom-CampusResponse([string]$Body, [string]$ResultField = 'result') {
    $json = $Body.Trim()
    if ($json -match '(?s)^dr1003\s*\((?<json>.*)\)\s*;?\s*$') { $json = $Matches.json }
    try {
        $data = $json | ConvertFrom-Json -ErrorAction Stop
    } catch {
        Stop-CampusOperation 'The portal returned invalid JSON or JSONP.'
    }
    if ($data -isnot [pscustomobject] -or $null -eq $data.PSObject.Properties[$ResultField].Value) {
        Stop-CampusOperation "The portal response has no $ResultField value."
    }
    return $data
}

function ConvertTo-CampusQuery($Fields) {
    return ($Fields.GetEnumerator() | ForEach-Object { $_.Key + '=' + [uri]::EscapeDataString([string]$_.Value) }) -join '&'
}

function ConvertTo-CampusBase64([string]$Value) {
    return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Value))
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
    $query = ConvertTo-CampusQuery $fields
    return "http://$($Settings.PortalIp):$($Settings.AuthPort)/eportal/?$query"
}

function New-CampusV4AuthUrl {
    param($Settings, [ValidateSet('login', 'logout')][string]$Action, [string]$SourceIp, $Page, [pscredential]$Credential)

    $fields = [ordered]@{
        callback = 'dr1003'
        login_method = '1'
        wlan_user_ip = $SourceIp
        wlan_user_ipv6 = ''
        wlan_user_mac = '000000000000'
        wlan_vlan_id = '0'
        wlan_ac_ip = ''
        wlan_ac_name = ''
        jsVersion = '4.5.2'
        program_index = $Page.program_index
        page_index = $Page.page_index
    }
    if ($Action -eq 'login') {
        if (-not $Credential) { Stop-CampusOperation 'The portal login requires saved credentials.' }
        $account = $Credential.UserName
        $password = $Credential.GetNetworkCredential().Password
        $fields.is_base64encode = '0'
        if ([string]$Page.no_filter_accandpwd -eq '1') {
            $account = ConvertTo-CampusBase64 $account
            $password = ConvertTo-CampusBase64 $password
            $fields.is_base64encode = '1'
        }
        $fields.user_account = $account
        $fields.user_password = $password
        $fields.authex_enable = ''
        $fields.uuid = ''
        $fields.terminal_type = '1'
        $fields.user_agent = 'Mozilla/5.0'
        $fields.enable_r3 = [int]$Page.enable_r3
        $fields.mac_type = '0'
        $fields.rcn = ''
        $fields.operate = 'portal_login'
    } else {
        # The browser sends placeholders here. The controller logs out the current client address.
        $fields.user_account = 'drcom'
        $fields.user_password = '123'
        $fields.ac_logout = [int]$Page.ac_logout
        $fields.register_mode = [int]$Page.register_mode
    }

    # AHU's public portal script uses the XOR of the bytes of its protocol key.
    $key = 0
    foreach ($byte in [Text.Encoding]::ASCII.GetBytes('drcom')) { $key = $key -bxor $byte }
    $wireFields = [ordered]@{}
    foreach ($field in $fields.GetEnumerator()) {
        $encoded = [Text.StringBuilder]::new()
        foreach ($byte in [Text.Encoding]::UTF8.GetBytes([string]$field.Value)) {
            $null = $encoded.Append(($byte -bxor $key).ToString('x2'))
        }
        $wireFields[$field.Key] = $encoded.ToString()
    }
    $wireFields.encrypt = '1'
    $wireFields.v = Get-Random -Minimum 500 -Maximum 10500
    $wireFields.lang = 'zh'
    $query = ConvertTo-CampusQuery $wireFields
    return "http://$($Settings.PortalIp):$($Settings.AuthPort)/eportal/portal/${Action}?$query"
}

function Get-CampusV4Page($Settings, [string]$SourceIp, [System.Net.CookieContainer]$Cookies, [string]$PortalHome) {
    $fields = [ordered]@{
        callback = 'dr1003'
        program_index = ''
        wlan_vlan_id = '0'
        wlan_user_ip = ConvertTo-CampusBase64 $SourceIp
        wlan_user_ipv6 = ''
        wlan_user_ssid = ''
        wlan_user_areaid = ''
        wlan_ac_ip = ''
        wlan_ap_mac = '000000000000'
        gw_id = '000000000000'
        jsVersion = '4.X'
        v = Get-Random -Minimum 500 -Maximum 10500
        lang = 'zh'
    }
    $query = ConvertTo-CampusQuery $fields
    $url = "http://$($Settings.PortalIp):$($Settings.AuthPort)/eportal/portal/page/loadConfig?$query"
    $response = Invoke-CampusHttp -Uri $url -SourceIp $SourceIp -Cookies $Cookies -Referer $PortalHome
    if ($response.Status -ne 200) { Stop-CampusOperation 'The portal page configuration request did not return HTTP 200.' }
    $result = ConvertFrom-CampusResponse $response.Body 'code'
    $page = $result.data
    if ($result.code -ne 1 -or [string]$page.login_method -ne '1' -or -not $page.program_index -or -not $page.page_index) {
        Stop-CampusOperation 'The portal did not provide a supported login configuration.'
    }
    if ([string]$page.enable_slide_verify -eq '1' -or [string]$page.enable_login_verify -eq '1') {
        Stop-CampusOperation 'The campus portal requires interactive verification. Open the official login page.'
    }
    return $page
}

function Assert-CampusConnection($Settings, $Campus, $Binding) {
    $current = Get-CampusInterface $Settings
    if ($current.IPAddress -ne $Campus.IPAddress) {
        Stop-CampusOperation 'The campus source IPv4 address changed during the operation.'
    }
    Assert-CampusNetwork $current $Binding
}

function Invoke-CampusAuth {
    param($Settings, $Campus, $Binding, [ValidateSet('login', 'logout')][string]$Action, [pscredential]$Credential)
    Assert-CampusNetwork $Campus $Binding
    $cookies = New-Object System.Net.CookieContainer
    $portalHome = "http://$($Settings.PortalIp)/"
    $session = Invoke-CampusHttp -Uri $portalHome -SourceIp $Campus.IPAddress -Cookies $cookies -Referer $portalHome
    if ($session.Status -ne 200) { Stop-CampusOperation 'The portal session request did not return HTTP 200.' }

    if ($Settings.AuthProtocol -eq 'EPortalV4') {
        $page = Get-CampusV4Page $Settings $Campus.IPAddress $cookies $portalHome
    }
    Assert-CampusConnection $Settings $Campus $Binding
    if ($Settings.AuthProtocol -eq 'EPortalV4') {
        $url = New-CampusV4AuthUrl -Settings $Settings -Action $Action -SourceIp $Campus.IPAddress -Page $page -Credential $Credential
    } else {
        $url = New-CampusAuthUrl -Settings $Settings -Action $Action -SourceIp $Campus.IPAddress -Credential $Credential
    }
    $response = Invoke-CampusHttp -Uri $url -SourceIp $Campus.IPAddress -Cookies $cookies -Referer $portalHome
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
    $acceptedIp = $null
    $alreadyOnline = $false
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            $campus = Get-CampusInterface $settings
            Assert-CampusNetwork $campus $binding
            $ip = $campus.IPAddress
            $legacy = $settings.AuthProtocol -eq 'Legacy'
            $online = $legacy -and -not $ForceLogin -and (Get-CampusConnectivity $ip $settings.PortalIp) -eq 'Online'
            if (-not $online -and $ip -ne $acceptedIp) {
                if (-not $credential) { $credential = Get-CampusCredential }
                $result = Invoke-CampusAuth -Settings $settings -Campus $campus -Binding $binding -Action login -Credential $credential
                $alreadyOnline = -not $legacy -and [string]$result.ret_code -eq '2' -and
                    [string]$result.msg -match '^\u7ec8\u7aefIP\u5df2\u5728\u7ebf[\uFF01!\u3002]?$'
                if ([string]$result.result -in @('1', 'ok') -or $alreadyOnline) {
                    $acceptedIp = $ip
                } elseif ($legacy -and (Get-CampusConnectivity $ip $settings.PortalIp) -eq 'Online') {
                    $online = $true
                } else {
                    Write-CampusLog '[FAIL] The campus portal rejected login.'
                    return 1
                }
            }
            if (-not $online) {
                $state = Get-CampusConnectivity $ip $settings.PortalIp
                if ($state -eq 'Captive') { $acceptedIp = $null }
                $online = $state -eq 'Online'
            }
            Assert-CampusConnection $settings $campus $binding
            if ($online) {
                if ($alreadyOnline) {
                    Write-CampusLog '[OK] The portal reports an existing session. Internet access verified.'
                } else {
                    Write-CampusLog '[OK] Internet access from the campus address verified.'
                }
                return 0
            }
            Write-CampusLog "[WARN] Login attempt $attempt/$MaxAttempts returned connectivity state $state."
        } catch {
            $acceptedIp = $null
            Write-CampusLog "[WARN] Login attempt $attempt/$MaxAttempts failed: $(Get-CampusFailureReason $_)"
        }
        if ($attempt -lt $MaxAttempts) { Start-Sleep -Seconds $RetrySeconds }
    }
    Write-CampusLog '[FAIL] Login could not be verified.'
    return 1
}

function Get-CampusSessionId($Rows, [string]$Ip, [string]$Mac) {
    $local = @($Rows | Where-Object { $_.ip -is [string] -and $_.ip -ceq $Ip })
    if ($local.Count -ne 1) {
        $script:NoUniqueSession = $true
        Stop-CampusOperation 'Self-service has no unique session for this campus IPv4. No device was disconnected.'
    }
    $id = $local[0].sessionId
    $reported = ([string]$local[0].mac) -replace '[:-]', ''
    if ($Mac -notmatch '^[0-9A-F]{12}$' -or $Mac -eq '000000000000' -or $reported -ne $Mac -or
        $id -isnot [string] -or [string]::IsNullOrWhiteSpace($id) -or
        @($Rows | Where-Object { $_.sessionId -eq $id }).Count -ne 1) {
        Stop-CampusOperation 'Self-service device or session identity could not be verified.'
    }
    return $id
}

function Get-CampusMac([guid]$AdapterId) {
    $nic = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { [guid]$_.Id -eq $AdapterId }
    return $nic.GetPhysicalAddress().ToString()
}

function Invoke-CampusSelfLogout($Settings, $Campus, $Binding) {
    $base = $Settings.SelfServiceUrl
    if ($Settings.AuthProtocol -ne 'EPortalV4' -or -not $Settings.SelfServiceLogout -or
        $base -cnotmatch '^http://172\.(?:1[6-9]|2[0-9]|3[01])\.\d+\.\d+:8080/Self$') {
        Stop-CampusOperation 'Unsupported self-service configuration.'
    }
    $jar = New-Object Net.CookieContainer
    function Request-SelfPage([string]$Path, $Form) {
        Assert-CampusConnection $Settings $Campus $Binding
        $reply = Invoke-CampusHttp -Uri ($base + $Path) -SourceIp $Campus.IPAddress -Cookies $jar -Referer "$base/login/" -Form $Form
        if ($null -eq $Form -and $reply.Status -ne 200 -and $Path -ne '/login/logout') {
            Stop-CampusOperation 'Unexpected self-service response. Check the official dashboard.'
        }
        return $reply
    }
    $login = Request-SelfPage '/login/?302=LI'
    if ($login.Body -notmatch 'class="form-group hide"\s+id="randomDiv"' -or
        $login.Body -notmatch 'var md5 = true;' -or $login.Body -notmatch 'name="checkcode"\s+value="([0-9]+)"') {
        Stop-CampusOperation 'Self-service requires manual sign-in or has changed its login form.'
    }
    $check = $Matches[1]
    $null = Request-SelfPage ('/login/randomCode?t=' + (Get-Random))
    $cred = Get-CampusCredential
    $account = ($cred.UserName -split '@', 2)[0]
    if ($account -notmatch '^[A-Za-z0-9_-]+$') { Stop-CampusOperation 'Unsupported self-service account format.' }
    $hash = [Security.Cryptography.MD5]::Create()
    try {
        $digest = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($cred.GetNetworkCredential().Password))).Replace('-', '').ToLowerInvariant()
    } finally { $hash.Dispose() }
    $verify = Request-SelfPage '/login/verify' ([ordered]@{foo='';bar='';checkcode=$check;account=$account;password=$digest;code=''})
    try {
        if ($verify.Status -notin 302,303 -or [uri]::new([uri]"$base/login/verify", $verify.Location).AbsoluteUri -cne "$base/dashboard") {
            Stop-CampusOperation 'Self-service sign-in was not confirmed. Check the official dashboard.'
        }
        $dashboard = Request-SelfPage '/dashboard'
        if ($dashboard.Body -cnotmatch ('"userName"\s*:\s*"' + [regex]::Escape($account) + '"')) {
            Stop-CampusOperation 'Self-service did not confirm the expected account.'
        }
        $null = Request-SelfPage ('/dashboard/refreshaccount?t=' + (Get-Random))
        $online = Request-SelfPage ('/dashboard/getOnlineList?_=' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
        if ($online.Body -notmatch '^\s*\[') { Stop-CampusOperation 'Invalid self-service session list.' }
        $rows = ConvertFrom-Json -InputObject $online.Body -ErrorAction Stop
        $id = Get-CampusSessionId $rows $Campus.IPAddress (Get-CampusMac $Campus.AdapterId)
        $offline = Request-SelfPage ('/dashboard/tooffline?sessionid=' + [uri]::EscapeDataString($id))
        $result = ConvertFrom-CampusResponse $offline.Body 'success'
        if ($result.success -isnot [bool] -or -not $result.success) { Stop-CampusOperation 'Self-service rejected logout.' }
    } finally {
        try { $null = Request-SelfPage '/login/logout' } catch { Write-CampusLog '[WARN] Self-service sign-out not confirmed.' }
    }
}

function Invoke-CampusLogout {
    $script:LogoutHelp = $null
    $script:NoUniqueSession = $false
    try {
        $settings = Get-CampusConfiguration
        $binding = Get-CampusNetworkBinding
        $campus = Get-CampusInterface $settings
        $result = Invoke-CampusAuth -Settings $settings -Campus $campus -Binding $binding -Action logout
        if ([string]$result.result -notin @('1', 'ok')) {
            $script:LogoutHelp = $settings.SelfServiceUrl
            if (-not $settings.SelfServiceLogout) {
                Stop-CampusOperation 'The portal rejected logout. The campus session may still be active.'
            }
            Invoke-CampusSelfLogout $settings $campus $binding
            $script:LogoutHelp = $null
        }
        foreach ($delay in 0, 400, 1200) {
            if ($delay) { Start-Sleep -Milliseconds $delay }
            $state = Get-CampusConnectivity $campus.IPAddress $settings.PortalIp
            Assert-CampusConnection $settings $campus $binding
            if ($state -eq 'Captive') {
                Write-CampusLog '[OK] Logout confirmed and the campus connection requires login.'
                return 0
            }
            if ($state -eq 'Unknown') { break }
        }
        if ($state -eq 'Online') { Stop-CampusOperation 'The campus connection still has Internet access after logout.' }
        Stop-CampusOperation 'Logout was accepted, but connectivity could not be verified.'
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
