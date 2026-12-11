#!/bin/bash
# Runs as root on the ops VM, sent by tools/desk/install. usage: on-vm.sh install|check|undo|host-key
set -euo pipefail
L=/usr/local/lib/desk S=/etc/systemd
NAME=desk PATHS=($L /usr/local/bin/desk /etc/desk/sshd_config /etc/sudoers.d/desk $S/system/desk-sshd.socket $S/system/desk-sshd@.service
  $S/system/sockets.target.wants/desk-sshd.socket $S/user/desk-notify.service $S/user/homelab-lead.service
  $S/user/default.target.wants/desk-notify.service $S/user/default.target.wants/homelab-lead.service)
CONFIG=(/etc/desk/keys /etc/ops/desk.json)
. ./on-vm-lib.sh
. ./values  # U and PORT, checked on the Mac
as_user() { runuser -u "$U" -- env XDG_RUNTIME_DIR="/run/user/$(id -u "$U")" "$@"; }
address() { tailscale ip -4 2>/dev/null | grep -E '^100\.[0-9.]+$' | head -1; }
fill() { local a; a=$(address) || true; [ -n "$a" ] || { echo "this VM has no Tailscale address yet" >&2; exit 1; }
  sed -i "s/@ADDRESS@/$a/; s/@PORT@/$PORT/; s/@USER@/$U/" ./*.service ./*.socket; A=$a; }
reload() {  # the desk again with the files that are there now, or stopped if there are none
  systemctl daemon-reload
  systemctl stop desk-sshd.socket 'desk-sshd@*' 2>/dev/null || true
  if [ -e $S/system/desk-sshd.socket ]; then systemctl start desk-sshd.socket; fi
  as_user systemctl --user daemon-reload
  if [ -e $S/user/desk-notify.service ]; then as_user systemctl --user restart desk-notify; else as_user systemctl --user stop desk-notify 2>/dev/null || true; fi
}

install_all() {
  fill; [ -d /etc/ops ] || { echo "run tools/ops/install first" >&2; exit 1; }
  # No password and no key file of its own, so this account exists only behind the desk's SSH server. Its home is root's.
  id desk >/dev/null 2>&1 || { useradd -r -M -d $L -s /bin/sh desk; usermod -p '*' desk; }
  [ ! -L /var/lib/desk ] || { echo "/var/lib/desk is a link; stopping" >&2; exit 1; }
  install -d -o desk -g desk -m 711 /var/lib/desk; install -d -m 755 /etc/desk
  runuser -u desk -- install -d -m 711 /var/lib/desk/bell  # as desk: the folder is desk's own and could hold a link
  [ -s /etc/desk/ssh_host_ed25519_key ] || ssh-keygen -q -t ed25519 -N '' -C desk -f /etc/desk/ssh_host_ed25519_key
  echo "$U ALL=(desk) NOPASSWD: $L/desk" >sudo.new; visudo -cqf sudo.new
  mkdir -p /run/sshd; sed 's/^AuthorizedKeysFile .*/AuthorizedKeysFile none/' sshd_config >try; /usr/sbin/sshd -t -f "$PWD/try"
  chmod o+x /etc/ops; backup
  install -d -m 755 $L $S/user; install -m 755 desk desk-notify $L/; install -m 755 wrapper /usr/local/bin/desk
  install -m 644 sshd_config /etc/desk/; configs
  install -m 440 sudo.new /etc/sudoers.d/desk
  install -m 644 desk-sshd.socket desk-sshd@.service $S/system/; install -m 644 desk-notify.service homelab-lead.service $S/user/
  systemctl daemon-reload; systemctl -q enable desk-sshd.socket; systemctl -q --global enable desk-notify homelab-lead
  reload; say "installed: the desk answers on $A port $PORT, for $(grep -c . keys || true) machine(s)"; host_key
}
configs() { install -m 644 keys /etc/desk/keys; install -o root -g desk -m 640 desk.json /etc/ops/desk.json; }
host_key() { say "host-key $(cut -d' ' -f1-2 /etc/desk/ssh_host_ed25519_key.pub)"; }
check() {
  BAD=0; fill; local f
  same desk $L/desk; same desk-notify $L/desk-notify; same wrapper /usr/local/bin/desk; same sshd_config /etc/desk/sshd_config; same keys /etc/desk/keys
  same desk.json /etc/ops/desk.json; same desk-sshd.socket $S/system/desk-sshd.socket; same desk-sshd@.service $S/system/desk-sshd@.service
  for f in desk-notify homelab-lead; do same $f.service $S/user/$f.service; need "$f starts with the user session" "[ -L $S/user/default.target.wants/$f.service ]"; done
  need "the desk runs and starts at boot" "systemctl -q is-active desk-sshd.socket && systemctl -q is-enabled desk-sshd.socket"
  need "it listens on $A port $PORT and nowhere else" "[ \"\$(ss -ltnH 'sport = :$PORT' | awk '{print \$4}')\" = $A:$PORT ]"
  need "the notes to the Lead run" "as_user systemctl --user -q is-active desk-notify"
  need "$U stays signed in without a terminal (linger)" "[ -e /var/lib/systemd/linger/$U ]"
  need "account desk has no password" "[ \"\$(getent shadow desk | cut -d: -f2)\" = '*' ]"
  need "account desk may not use sudo" "! sudo -l -U desk | grep -q 'may run'"
  need "account desk cannot read a token" "! runuser -u desk -- sh -c 'cat /etc/ops/write.token || cat /etc/ops/read.token'"
  need "desk answers $U" "as_user desk list"
  host_key; return $BAD
}
case $1 in
  install) install_all;;
  check) check;;
  host-key) host_key;;
  undo) restore; reload; say "kept: the requests in /var/lib/desk, the host key in /etc/desk and the account desk";;
  *) exit 2;;
esac
