# 运维与恢复

## 网络和权限

| 入口 | 允许范围 |
| --- | --- |
| 云公网 UDP 51820 / 51821 | WireGuard 管理 peer / 游戏 peer，各设备独立密钥 |
| 云公网 TCP 25565 | 开服时由 systemd 接收，转发到 10.77.20.2:25565 |
| 云管理 IP 的 TCP 443、SSH | 管理 peer；公网 SSH 沿用已有维护策略 |
| 127.0.0.1:23333 | 云端 Caddy 到 Web |
| 10.77.10.2:24444 | Windows Daemon，来自 10.77.10.1 |
| 10.77.20.2:25565 | 游戏转发器及授权私网玩家 |

TUI 只应交给可信维护者。它通过专用 SSH sudoers 调用控制实例，权限独立于网页登录身份。普通玩家使用游戏地址。临时 Windows 用户可以访问系统授予普通用户读取权限的文件；应单独核查其他磁盘和开发目录的 ACL。运行时账号使用随机密码和普通权限，专用组保留以承载 ACL。服务端代码、脚本及管理员备份应置于游戏账号不可写的位置。

公开示例启用在线认证和白名单。原部署曾选择离线、免密码、无白名单。复现该选择需关服后设置 online-mode、white-list、enforce-whitelist 和 enforce-secure-profile 均为 false，确认 ops.json 为空，并审查模组权限。任何知道地址的人均可冒用其他昵称，玩家资料和物品也会受影响。管理操作通过受保护的控制台完成。切换在线/离线身份会影响玩家 UUID，先备份世界和玩家数据。

## 正常关服和中断

菜单 2 会先发送 stop，等实例结束，再关闭公网 socket 和代理服务，停止节点、删除本次临时账号并恢复项目防火墙规则。只有成功提示才表示本次操作完成。云端 Web、Caddy、云安全组规则、已信任的 CA、专用目录和规则定义均属于长期安装。脚本不会编辑 Windows hosts。仅停止网页实例或突然断电时，本机清理可能尚未执行。

在管理员 PowerShell 查看现场：

```powershell
Get-Service 'WireGuardTunnel$mc-*'
Get-NetFirewallRule -Name 'MCLink-*' | Select Name,Enabled
Get-LocalUser | Where-Object Name -like 'MCLinkTmp*'
Get-ScheduledTask -TaskName 'MCLink-Session-Daemon' -ErrorAction SilentlyContinue
Get-NetTCPConnection -State Listen | Where-Object LocalPort -in 24444,25565
```

云端用 `systemctl is-active mc-link-web mc-link-caddy mc-link-public-game.socket mc-link-public-game.service` 逐项查看。若游戏仍在运行，先恢复节点并正常停服。关服后重新选择 2；若仅有停止的任务或残留账号，可运行 `.\mc-tui-node.ps1 -Action Clean`。组名、SID、任务所有者及有无活动进程都会影响清理。若转发关停失败，登录管理 SSH 或云控制台执行 `sudo systemctl stop mc-link-public-game.socket mc-link-public-game.service`。

## 防火墙和回滚

新装脚本只建立初始停用的 MCLink 规则。已有 Windows Java 整程序 Block 会优先于 Allow。开源包支持原部署由管理员保存的 `C:\ProgramData\MCLink\java-tcp-rule-before.json` 基线（Name、Program、Profile、LocalPort）。仅在确认其对应正确的已启用 Public、Inbound、TCP、Any 端口的 Java 阻止规则，且其他过滤条件匹配时采用。否则保留原规则，给该实例配独立 Java 路径并重新核对有效防火墙策略。初始规则应处于空闲状态；其他软件不要共用项目规则或隧道。组策略下发的规则需要单独核查。

安装前单独备份会修改的配置、服务定义、证书指纹、ACL 和防火墙状态。停服后可用 `-Action RestoreFirewall` 恢复已记录的单条 Java 规则和项目空闲规则。新装规则可在核对名称后使用 `Get-NetFirewallRule -Group MCLinkPack` 列出，按已确认名称移除。本机隧道服务可用 WireGuard 的 /uninstalltunnelservice 分别解除注册。卸载前先移除本项目授予的批处理登录权、按安装记录恢复 ACL，再删除专用组。保留世界和备份。

云端先停游戏转发和私有面板，再停两条项目隧道，然后停止 mc-wireguard-firewall；它仅移除 inet mc_wireguard 表。按安装清单撤销 sudoers、systemd 单元和 drop-in，再 daemon-reload。只撤销本项目新增的云安全组条目及已核对指纹的 CA 信任；共享的转发设置按原值还原。防火墙维护期间通过第二个 SSH 会话确认管理可用，保留云控制台恢复路径。

## 备份与恢复

本发行版保留手动备份流程。关服后自动 Restic 和独立云备份账号尚未接入 TUI。独立备份账号应能读实例目录、写备份仓库，游戏账号无权读仓库凭据。仓库可选独立磁盘或经管理网连接的 SFTP 路径。只在空的新仓库执行一次 restic init，密码交由备份账号安全输入或凭据管理器提供。

```powershell
restic -r <仓库位置> backup 'C:\ProgramData\MCLink\Instances\survival'
restic -r <仓库位置> snapshots
restic -r <仓库位置> check
restic -r <仓库位置> restore <快照ID> --target <独立的空恢复目录>
```

恢复时先校验 level.dat、region、playerdata 和服务端配置，再用存档副本启动测试实例。确认后才安排切换。发生故障时保留原现场，不在玩家在线期间复制活动世界或传输大备份。

## 常见故障

- 公网连不上：用选项 5 确认出现 Done，检查云安全组 TCP 25565、socket 监听的云网卡地址及云端至 10.77.20.2:25565 的连通性。
- 浏览器打不开：使用完整 HTTPS 地址，检查管理隧道握手、Caddy 和已信任根证书。登录后打不开控制台时，确认 dataPlane 为 proxy，云端可以到达 Windows 的 24444。
- TUI 认证失败：核对 SSH 端口、ED25519 主机指纹、受保护的私钥路径、sudoers 和云端已安装的固定 JS 助手。管理入口变化后先独立核对新指纹。
- 玩家互相不可见：核对是否连到同一实例和维度，检查旁观、隐身及模组设置。客户端「向局域网开放」会启动另一个游戏会话。
- 延迟过高：记录满员时 TPS、MSPT、内存和网络抖动，分别观察云带宽与本机主线程。备份安排在关服后，再根据实测调整视距和模拟距离。
