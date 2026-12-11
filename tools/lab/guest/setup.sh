# Runs as root inside the lab VM, through the Proxmox guest agent. Safe to run again.
# Values arrive as shell assignments in front of this script: VM_NAME GATEWAY IMAGES_GIB
set -euo pipefail
LOG=/var/log/lab-setup.log; touch "$LOG"; chmod 600 "$LOG"
die() { echo "$*" >&2; exit 1; }
quiet() { "$@" >>"$LOG" 2>&1 || die "failed: $1 ${2:-}: $(tail -1 "$LOG" | cut -c1-250)"; }
main() {
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
  cloud-init status --wait >>"$LOG" 2>&1 || [ $? = 2 ] || die "first-boot setup failed"
  [ "$(hostname)" = "$VM_NAME" ] || quiet hostnamectl set-hostname "$VM_NAME"
  . /etc/os-release
  install -d -m 0755 /usr/share/keyrings
  if [ ! -s /etc/apt/sources.list.d/tailscale.list ]; then
    quiet curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/$VERSION_CODENAME.noarmor.gpg" -o /usr/share/keyrings/tailscale-archive-keyring.gpg
    quiet curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/$VERSION_CODENAME.tailscale-keyring.list" -o /etc/apt/sources.list.d/tailscale.list
  fi
  # Ubuntu's own Incus (6.0.0) cannot run current Docker inside a container. This is the Incus maintainers' long-term release.
  if [ ! -s /etc/apt/sources.list.d/zabbly-incus.sources ]; then
    command -v gpg >/dev/null || { quiet apt-get -qy update; quiet apt-get -qy install gnupg; }
    quiet curl -fsSL https://pkgs.zabbly.com/key.asc -o /run/zabbly.asc
    [ "$(gpg --show-keys --with-colons /run/zabbly.asc 2>/dev/null | awk -F: '/^fpr/{print $10; exit}')" = 4EFC590696CB15B87C73A3AD82CC8797C838DCFD ] || die "the Incus signing key is not the expected one"
    install -D -m 644 /run/zabbly.asc /etc/apt/keyrings/zabbly.asc
    printf 'Enabled: yes\nTypes: deb\nURIs: https://pkgs.zabbly.com/incus/lts-6.0\nSuites: %s\nComponents: main\nArchitectures: amd64\nSigned-By: /etc/apt/keyrings/zabbly.asc\n' "$VERSION_CODENAME" >/etc/apt/sources.list.d/zabbly-incus.sources
    printf 'Unattended-Upgrade::Origins-Pattern { "site=pkgs.zabbly.com"; "site=pkgs.tailscale.com"; };\n' >/etc/apt/apt.conf.d/52lab-updates
  fi
  quiet apt-get -o DPkg::Lock::Timeout=600 -qy update
  quiet apt-get -o DPkg::Lock::Timeout=600 -qy install --no-install-recommends incus btrfs-progs dnsmasq-base nftables tailscale unattended-upgrades jq
  # Nobody signs in to this VM: it is managed through the guest agent and the Incus API.
  quiet systemctl disable --now ssh.socket ssh.service
  quiet systemctl enable --now incus.socket incus.service tailscaled

  incus storage show tests >/dev/null 2>&1 || quiet incus storage create tests btrfs size="${IMAGES_GIB}GiB"

  # Containers get the internet. They do not get this VM, each other's networks, the home network or the tailnet.
  cat >/etc/nftables.d-lab.nft <<NFT
table inet lab
delete table inet lab
table inet lab {
  chain input { type filter hook input priority -10; policy accept;
    iifname "lab-*" udp dport { 53, 67, 547 } accept
    iifname "lab-*" tcp dport 53 accept
    iifname "lab-*" ip6 nexthdr icmpv6 accept
    iifname "lab-*" drop
  }
  chain forward { type filter hook forward priority -10; policy accept;
    iifname "lab-*" ct state established,related accept
    iifname "lab-*" ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10, 224.0.0.0/4 } drop
    iifname "lab-*" ip6 daddr { fc00::/7, fe80::/10, ff00::/8 } drop
    iifname "lab-*" oifname "tailscale0" drop
  }
}
NFT
  cat >/etc/systemd/system/lab-firewall.service <<'UNIT'
[Unit]
Description=Keep lab containers away from this VM and from private networks
Before=incus.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/nftables.d-lab.nft
[Install]
WantedBy=multi-user.target
UNIT
  cat >/usr/local/sbin/lab-cleanup <<'PY'
#!/usr/bin/python3
"""Remove test containers older than 24 hours. `user.keep-until` (a UTC date, at most 14 days ahead) keeps one longer."""
import datetime as d, json, subprocess, sys
def incus(*a): return subprocess.run(["incus", *a], check=True, capture_output=True, text=True).stdout
now = d.datetime.now(d.timezone.utc)
for c in json.loads(incus("list", "--all-projects", "--format=json")):
    made = d.datetime.fromisoformat(c["created_at"][:19] + "+00:00")
    end = made + d.timedelta(hours=24)
    try:
        keep = d.datetime.fromisoformat(c["config"].get("user.keep-until", "")).replace(tzinfo=d.timezone.utc)
        end = max(end, min(keep, made + d.timedelta(days=14)))
    except ValueError:
        pass
    if now > end:
        print("removing", c["project"], c["name"], flush=True)
        if "--check" not in sys.argv:
            subprocess.run(["incus", "delete", "--force", "--project", c["project"], c["name"]], check=False)
PY
  chmod 755 /usr/local/sbin/lab-cleanup
  printf '[Unit]\nDescription=Remove old test containers\n[Service]\nType=oneshot\nExecStart=/usr/local/sbin/lab-cleanup\n' >/etc/systemd/system/lab-cleanup.service
  printf '[Unit]\nDescription=Remove old test containers every hour\n[Timer]\nOnCalendar=hourly\nPersistent=true\n[Install]\nWantedBy=timers.target\n' >/etc/systemd/system/lab-cleanup.timer
  quiet systemctl daemon-reload
  quiet systemctl enable lab-firewall.service; quiet systemctl restart lab-firewall.service
  quiet systemctl enable --now lab-cleanup.timer
  echo "ok incus $(incus version 2>/dev/null | awk '/Server/{print $3}')"
}
main </dev/null
exit
