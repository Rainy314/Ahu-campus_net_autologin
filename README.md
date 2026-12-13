# Ahu-campus_net_autologin

在 Windows 上登录和注销安徽大学的 DrCOM 校园网，也可以在登录 Windows 时自动尝试一次。请使用自己的校园网账号。

## 配置

1. 将项目解压或克隆到准备长期保留的目录。脚本使用 Windows 自带的 **Windows PowerShell 5.1**，通过 Windows 网络 CIM 提供程序查询网卡和路由。
2. 将 `campus.config.example.json` 复制为同目录的 `campus.config.json`，用文本编辑器填写下表的项目。校园网地址以所在校区的官方门户或校园网服务人员提供的信息为准。
3. 先连接已确认的官方校园网，在项目目录打开 PowerShell 并运行以下命令。核对脚本显示的 Windows 网络配置文件、网卡和门户地址，确认后输入 `BIND`。脚本把当前电脑上的网络配置文件 ID 和网卡 ID 保存在 `campus.network.json`。

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\set-campus-network.ps1
   ```

4. 运行以下命令，按提示输入校园网账号和密码。如官方门户要求账号带运营商后缀，将后缀一并输入。

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\set-credentials.ps1
   ```

| 设置 | 如何填写 |
| --- | --- |
| `PortalIp` | 必填，DrCOM 校园网登录门户的 IPv4 地址。 |
| `AccessControllerIp` | 必填，所在校区的 DrCOM 接入控制器 IPv4 地址。`Legacy` 认证会将其填入 `wlan_ac_ip`。 |
| `AuthPort` | 认证接口端口。当前安徽大学 ePortal 4 门户使用 `803`，其他校区以实际配置为准。 |
| `AuthProtocol` | 当前门户使用 `EPortalV4`。未设置此项的旧配置继续使用 `Legacy`。 |
| `CampusCidr` | 必填，所在校园网络实际分配给设备的 IPv4 网段，使用 CIDR 格式。 |
| `SelfServiceUrl` | 可选。填写学校公布的自助服务网址。双击注销遇到门户拒绝时，可以在浏览器打开该网址，自行登录。 |
| `SelfServiceLogout` | 可选，默认关闭。确认学校自助服务接受同一学号和密码后，可设为布尔值 `true`。仅适用于 ePortal 4 和学校当前的 `http://内网IPv4:8080/Self` 页面，支持 172.16.0.0/12 的服务地址。 |

账号和密码保存在本地 `credentials.xml`。账号在此文件内可读，密码由 Windows DPAPI 加密，并与当前 Windows 用户和电脑绑定。更换电脑、Windows 用户或校园网密码后，重新运行 `set-credentials.ps1`。请保留本地的配置、网络绑定和凭据文件。

门户沿用 HTTP 协议。HTTP 无法验证服务端身份，账号和密码随请求 URL 发送。ePortal 4 的字段编码可逆，无法提供 HTTPS 的传输保密性。Windows 网络绑定用于降低接错网络时误发凭据的风险，请在已确认的官方校园网上使用。

## 使用

| 操作 | 入口 |
| --- | --- |
| 登录 | 双击 `auto-login.bat`。 |
| 注销 | 双击 `auto-logout.bat`。 |
| 启用随 Windows 登录 | 双击 `setup-task.bat`，为当前用户安装启动快捷方式。 |
| 切回校园网时登录 | 在绑定网络后运行 `setup-task.bat -OnCampusReturn`，注册网络连接事件任务。 |
| 关闭自动登录 | 双击 `remove-startup.bat`，移除当前用户的启动入口和网络连接任务。 |

安装启动项后，每次登录 Windows 会执行一次登录重试流程。如果移动项目目录，请从新目录重新运行 `setup-task.bat`。曾经手动配置计划任务的用户可在 Windows 任务计划程序中停用旧任务，以免启动两次。

登录默认最多尝试 5 次，间隔 5 秒。切网任务只监听绑定的 Windows 网络配置文件连接事件，最多尝试 3 次，间隔 2 秒。注销后 60 秒内跳过切网重登。变更绑定或移动目录后，请重新运行相应的安装命令。

脚本检查物理网卡的校园 IPv4 和门户路由，并核对绑定时保存的 Windows 网络配置文件及网卡。匹配失败会停止认证。更换电脑或网卡、Windows 重建网络配置文件、切换校区或门户配置变化后，请在确认官方网络和配置后重新运行 `set-campus-network.ps1`。发现多个合格网卡时，请断开多余的校园网连接再试。

HTTP 请求和联网探针均绑定选中的校园 IPv4，探针要求收到 Microsoft 的预期正文。使用 ePortal 4 时，脚本先获取门户页面配置，再确认认证成功或该校园 IPv4 已在线，最后检查联网。使用旧协议时，联网探针已通过即可提前退出。排查时可以强制发起一轮通过相同网络核对的认证。

```cmd
auto-login.bat -ForceLogin -MaxAttempts 1
```

返回码 `0` 表示操作成功或切网任务处于注销冷却期。`1` 表示失败或无法确认。`2` 表示当前会话已有操作在运行。日志文件 `campus-net.log` 记录具体结果，到约 512 KiB 后轮换。

门户明确拒绝注销时，启用后备流程的脚本会去掉账号的运营商后缀，按学校表单将学号和密码的 MD5 摘要提交给配置的自助服务。该摘要经 HTTP 传输，应像密码一样保护。只在确认官方地址后启用。出现交互验证时请手动登录。

自助服务只对本人“在线信息”中唯一匹配本机 IPv4 和网卡 MAC、且会话编号唯一的记录提交注销。列表为空、设备不符或会话不明确都会停止。不会批量下线或解绑设备。退出自助服务网页本身不会结束上网会话。

注销成功要求门户或自助服务接受请求、校园网连接保持一致，且探针检测到认证页或指向配置门户的重定向。超时、仍能访问外网或两处均未确认时会报告失败。其他网卡仍可能提供上网通道。

## 本地验证

在 Windows 上运行以下命令。测试使用合成门户配置和凭据，网络测试只连接本机回环地址。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\offline-tests.ps1
```
