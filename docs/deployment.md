# 首次部署

以下示例固定使用管理网 10.77.10.0/24、游戏网 10.77.20.0/24。云端均为 .1，Windows 均为 .2。先检查本机、路由器及 VPN 路由是否冲突。各端独立安装，保留云控制台和第二个 SSH 会话。

## 1. 确认目录与依赖

Windows 使用原生 64 位 Windows PowerShell 5.1、本机 WireGuard、OpenSSH 客户端、Node.js 24 和适配游戏版本的 Java。Ubuntu 需要 systemd、OpenSSH、wireguard-tools、nftables、Node.js 24、Caddy 和 MCSManager Web。云主机上的 `systemd-socket-proxyd` 必须支持服务模板里的两个参数；可用 `/usr/lib/systemd/systemd-socket-proxyd --help` 核对。服务器端组件和依赖按上游发布包准备。 [MCSManager 分布式部署](https://docs.mcsmanager.com/zh_cn/advanced/distributed.html) · [WireGuard](https://www.wireguard.com/install/) · [Fabric 服务端](https://fabricmc.net/use/server/)

现有生产节点请在独立副本中填写配置。只替换已审阅并备份的文件；初始化脚本用于空目录。Windows TUI 会请求 UAC，正式运行的脚本目录必须只有管理员、SYSTEM 和可信维护者可以写入。云端脚本由 root 安装。

## 2. 配置双隧道

1. 每条隧道两端分别生成密钥。Windows 可在 WireGuard 界面创建空隧道并复制公钥。Linux 可在 root 的私有目录运行 `umask 077; wg genkey > mgmt.key; wg pubkey < mgmt.key > mgmt.pub`，游戏网另用一对。仅交换公钥。
2. 在仓库外复制 `wireguard/cloud/` 和 `wireguard/windows/` 中的模板。填入各自私钥和对端公钥，将示例公网地址换成实际地址。云端保存为 `/etc/wireguard/mc-mgmt.conf` 和 `mc-game.conf`，权限 0600。Windows 侧同名，放在仅管理员和 SYSTEM 可读的目录。
3. 管理员 PowerShell 用 `& "$env:ProgramFiles\WireGuard\wireguard.exe" /installtunnelservice <配置文件绝对路径>` 分别注册两条 Windows 服务。将 `WireGuardTunnel$mc-mgmt`、`WireGuardTunnel$mc-game` 的启动类型设为手动，完成设置后停止两条服务，交给 TUI 管理。PowerShell 中带美元符号的服务名请用单引号。
4. 云安全组和主机现有防火墙放行 UDP 51820（管理设备来源）、UDP 51821（游戏节点及所需私网玩家来源），保留已验证的 SSH 来源。公网直连需要放行 TCP 25565。管理面板仅通过隧道的 443 访问，23333、24444 无需公网规则。
5. 若使用私网玩家，为每台设备复制 `player.conf.example`，使用独立密钥和从 .101 开始的唯一地址。云端游戏配置逐人登记 `[Peer]`、公钥及该玩家的单个 /32；只为这种跨 peer 转发启用 IPv4 forwarding，并核对现有 FORWARD 策略。公网直连使用本地 TCP 代理，不要求启用内核转发。移动管理员按同样方式加入管理网，使用独立 /32 和管理端口。两种隧道都保留分流。

## 3. 云端管理和按需转发

1. 从官方发行包准备 Web 及其全部运行依赖，根目录安排在 `/opt/mc-link-panel/web`（含 app.js 及 public）。Node 可执行文件放在 `/opt/mc-link-panel/node/node`，Caddy 放在 `/opt/mc-link-panel/bin/caddy`。这些代码目录由 root 拥有。分别建立无登录系统账户及同名组 `mcsm-web`、`mc-caddy`，创建 `/var/lib/mc-link-panel/web` 和 `/var/lib/mc-link-panel/caddy`，交各自所有、权限 0700。将 Web 工作目录的 `public` 软链接到发行包的 `public`。
2. 备份现有网络配置。用 `ip -br -4 addr` 查看云主机业务网卡地址。在本项目根目录运行 `sudo sh cloud/install-files.sh 云网卡IPv4`。云平台使用 NAT 时填写网卡实际持有的地址。脚本校验 nft 语法、写入项目服务文件并重读 systemd；同名文件存在时会停止。SSH 使用非 22 端口时，同步修改项目 nft 管理网入口允许的 SSH 端口。已有防火墙的拒绝规则仍可能生效，需要分别核对。
3. 按 `cloud/sudoers.example` 填入实际管理用户，执行 `visudo -cf 文件名` 后用 0440 安装到 `/etc/sudoers.d/mclinkpack`。若现有部署采用旧版 TUI，请同时安装 root 所有的 `cloud/mc-tui-daemon.cjs` 到 `/opt/mclinkpack/mc-tui-daemon.cjs`。开源版 SSH 调用这个固定文件。
4. 首次生成 Web 配置时，可为 mc-link-web.service 加临时 systemd drop-in，内容为 `[Service]` 换行 `PrivateNetwork=yes`。daemon-reload 后启动 Web 生成默认配置，再停 Web。编辑工作目录下的 `data/SystemConfig/config.json`，保留生成的其他字段，设置 `httpIp="127.0.0.1"`、`httpPort=23333`、`dataPlane="proxy"`。移除刚加的临时 drop-in，重新 daemon-reload。升级时检查目标版本仍支持 proxy 模式。 [配置文件位置](https://docs.mcsmanager.com/zh_cn/ops/config_files.html)
5. 启用基础服务，先确认 SSH 与其他业务仍然可用。公网游戏 socket 保持手动。

```sh
sudo systemctl enable --now mc-wireguard-firewall.service wg-quick@mc-mgmt wg-quick@mc-game
sudo systemctl enable --now mc-link-web mc-link-caddy
sudo ss -lntup
sudo nft list table inet mc_wireguard
```

6. 在已授权管理设备启用管理隧道。通过已验证 SSH 或云控制台取得 `/var/lib/mc-link-panel/caddy/caddy/pki/authorities/local/root.crt` 公共证书，独立核对 SHA-256 指纹后导入管理员设备受信任根。打开 `https://10.77.10.1` 并创建首个面板管理员。面板通过代理数据模式处理浏览器的 WSS 请求，Daemon 仅向云面板的隧道地址提供服务。若只能登录而打不开控制台，检查 Web 配置和浏览器 WebSocket 请求。 [Caddy 本地 HTTPS](https://caddyserver.com/docs/automatic-https#local-https)

## 4. 准备 Windows 计算节点和实例

1. 新装节点使用管理员 PowerShell 运行 `.\windows\Initialize-Layout.ps1`。它创建专用目录、MCLinkSessions 本地组、批处理登录权和 NTFS ACL。解压官方 Daemon 和完整依赖到 `C:\ProgramData\MCLink\Daemon\mcsmanager\daemon`，确保 `app.js` 存在。Node 入口为 `C:\Program Files\nodejs\node.exe`。
2. 在 Daemon 的 `data\Config\global.json` 保留本版本默认字段，设置 `ip="10.77.10.2"`、`port=24444`。首次准备配置时从该版本模板取默认值，使用本机安全随机源生成独立 key，例如 Node 的 `crypto.randomBytes(32).toString('hex')`；只写到受 ACL 保护的配置，避免终端记录密钥。组只需能改 Daemon 的 data、logs、tmp 和 Instances。Backups 由维护者控制。
3. 按实际 Java 路径运行 `.\windows\Initialize-Firewall.ps1 -JavaExe 'C:\实际路径\bin\java.exe'`。初始规则停用，开服时启用。已有整程序 Java 入站阻止规则时参阅运维文档。执行 `.\mc-tui-node.ps1 -Action Start` 启动临时节点；该步骤可在取得游戏实例编号前执行。
4. 在面板「节点管理」新增 Windows 节点，填写 10.77.10.2、24444 和独立 Daemon key。在专用 `C:\ProgramData\MCLink\Instances\survival` 中准备 Fabric 服务端，启动器文件名使用 `fabric-server-launch.jar`。使用者自行阅读并接受 [Minecraft EULA](https://www.minecraft.net/eula)。按版本复制服务端兼容的模组和配置，保留客户端原目录。新世界可采用 `game/server.properties.example`，复制后命名为 `server.properties`。迁入存档前先备份到独立位置。
5. 在面板新建原生控制台实例，工作目录指向该实例目录，停止命令设为 `stop`，关闭自动开服和崩溃重启。启动命令示例为 `"C:\实际路径\bin\java.exe" -Xms2G -Xmx6G -jar fabric-server-launch.jar nogui`。根据机器和模组负载再调内存。记录面板给出的 32 位十六进制实例 UUID。
6. 从 config.example.json 建立本地配置并修改全部示例值，私钥放到仓库外。在云控制台核对 `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`。从该控制台复制公钥的算法和公钥字段，在项目目录创建纯文本 `mc-tui-known-hosts`，内容是一行 `10.77.10.1 ssh-ed25519 <已核对的主机公钥>`。私网和公网 SSH 回退共用这个主机别名。
7. 双击 MC-TUI.cmd。示例默认在线验证并启用白名单；管理员首次用控制台执行 `whitelist add 玩家名`。需要正版玩家直接加入时，可在关服后设置 `white-list=false`、`enforce-whitelist=false` 并重启。选择离线免密码入口的身份影响见运维文档。
