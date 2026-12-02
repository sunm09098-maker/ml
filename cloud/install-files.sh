#!/bin/sh
# Fresh install: stage templates only. Never start services or alter cloud security groups.
set -eu
[ "$(id -u)" = 0 ] || { echo "Run as root" >&2; exit 1; }
cd "$(dirname "$0")"
bind=${1:?Pass the IPv4 address assigned to the cloud network interface}
ip -4 -o addr show scope global | awk '{split($4,a,"/");print a[1]}' | grep -Fxq -- "$bind" || { echo "Address is not assigned to this host" >&2; exit 1; }
case "$bind" in 10.77.10.*|10.77.20.*) echo "Select the cloud uplink, not WireGuard" >&2; exit 1;; esac
units="/etc/systemd/system"
for f in "$units/mc-link-web.service" "$units/mc-link-caddy.service" "$units/mc-link-public-game.service" "$units/mc-link-public-game.socket" "$units/mc-wireguard-firewall.service" "$units/wg-quick@mc-game.service.d/10-firewall.conf" "$units/wg-quick@mc-mgmt.service.d/10-firewall.conf" /etc/nftables.d/mc-wireguard.nft /etc/mc-link-panel/Caddyfile /opt/mclinkpack/mc-tui-daemon.cjs; do
  if [ -e "$f" ] || [ -L "$f" ]; then echo "Existing file: $f; aborting before installation" >&2; exit 1; fi
done
nft -c -f mc-wireguard.nft
install -D -m 0644 Caddyfile /etc/mc-link-panel/Caddyfile
install -D -m 0644 mc-wireguard.nft /etc/nftables.d/mc-wireguard.nft
install -D -m 0644 mc-tui-daemon.cjs /opt/mclinkpack/mc-tui-daemon.cjs
for unit in mc-link-web mc-link-caddy mc-link-public-game mc-wireguard-firewall; do
  install -m 0644 "$unit.service" "$units/$unit.service"
done
for iface in mc-mgmt mc-game; do
  install -D -m 0644 10-firewall.conf "$units/wg-quick@$iface.service.d/10-firewall.conf"
done
sed "s/CLOUD_BIND_IPV4/$bind/g" mc-link-public-game.socket.example > "$units/mc-link-public-game.socket"
chmod 0644 "$units/mc-link-public-game.socket"
systemctl daemon-reload
echo "Files installed. Follow docs/deployment.md before enabling services."
