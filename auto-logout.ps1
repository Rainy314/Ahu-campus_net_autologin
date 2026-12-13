#Requires -Version 5.1
#Requires -PSEdition Desktop
param([switch]$Interactive)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'campus-common.ps1')
$code = Invoke-CampusLocked {
    try { [IO.File]::WriteAllText((Join-Path $PSScriptRoot '.last-logout'), '') }
    catch { Write-CampusLog '[WARN] Cannot save reconnect cooldown.' }
    Invoke-CampusLogout
}
if ($Interactive -and $code -eq 1) {
    $shell = New-Object -ComObject WScript.Shell
    $message = '未能确认校园网已下线。请查看 campus-net.log 中的最后一条记录。'
    if ($script:LogoutHelp) {
        $message = '校园网拒绝了注销请求，当前连接可能仍在使用。是否打开学校的用户自助服务页面？'
        if ($script:NoUniqueSession) {
            $message = '门户拒绝注销，自助服务也没有唯一匹配本机的在线记录。未执行设备下线。是否打开自助服务核对“在线信息”？'
        }
        if ($shell.Popup($message, 30, '校园网注销失败', 308) -eq 6) {
            Start-Process $script:LogoutHelp
        }
    } else {
        $null = $shell.Popup($message, 15, '校园网注销未确认', 48)
    }
}
exit $code
