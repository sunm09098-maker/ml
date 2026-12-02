# MCLinkPack

在 Windows 电脑上运行 Minecraft Java，在 Ubuntu 云服务器上运行 MCSManager Web 和游戏转发。开服后，朋友在「多人游戏 → 直接连接」输入云端地址即可加入。世界、模组和游戏进程都在 Windows 上。

```text
朋友 ── TCP 25565 ──► 云端按需转发 ── WireGuard 游戏网 ──► Windows Fabric
管理员 ── WireGuard 管理网 ──► Caddy HTTPS/WSS ──► MCSManager Web
                                                    └──► Windows Daemon
Windows TUI ── 固定主机公钥的 SSH ──► 云端转发控制和实例操作
```

## 从哪里开始

首次获取项目可从 [GitHub Releases](https://github.com/sunm09098-maker/ml/releases) 下载版本源码。各版本的变更见 [更新记录](CHANGELOG.md)。

| 你想做的事 | 入口 |
| --- | --- |
| 第一次搭建两端、填写配置或接入现有部署 | [部署指南](docs/deployment.md) |
| 已配置好，今天想开服、关服或让朋友加入 | [终端面板使用教程（TXT）](docs/player-guide.txt) |
| 检查隔离、恢复防火墙、备份或回滚 | [运维与恢复](docs/operations.md) |
| 查看参考版本、已验证范围和已知限制 | [验证记录](docs/verification.md) |

完成一次性部署后，双击 **MC-TUI.cmd**。按 **1** 开服，按 **5** 看日志，出现 `Done` 后把地址发给朋友。按 **2** 正常保存并关闭。云端管理面板继续运行。

## 目录

- 根目录的 PowerShell 脚本和 CMD 是 Windows 管理入口。复制 `config.example.json` 为 `config.local.json`，填写自己的 SSH 用户、公网地址、端口、私钥路径和实例 UUID。
- `windows/` 准备新节点的权限和防火墙。运行中的 Daemon 和游戏使用临时低权限账号。
- `cloud/` 提供 systemd 服务、Caddy、nftables、按需转发器配置和只接受四种实例操作的 Node.js 客户端。
- `wireguard/` 提供两端及可选私网玩家的配置模板。`game/` 提供新世界的服务端参数。
- `tests/` 提供离线自检。在 Windows 项目根目录运行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\verify.ps1`，需要 Node.js 24。GitHub Actions 在推送和拉取请求时运行同一套检查。

这是现有双机部署的可配置源码。发布内容不含第三方二进制、私钥、玩家记录、模组或世界。支持普通玩家公网直连及可选的私网接入。公网直连使用 TCP 代理，游戏端会看到代理的隧道地址；按 IP 封禁可能影响所有公网玩家。

## 许可

本项目自有脚本、模板与文档采用 [MIT 许可证](LICENSE)。Minecraft 的服务端由使用者自行获取并接受 EULA。MCSManager、Fabric、Java、Node.js、WireGuard、Caddy、Restic 及各模组沿用各自的许可证。
