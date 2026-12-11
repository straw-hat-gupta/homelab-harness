#!/bin/bash
# Runs on a workbox as its normal user, sent by client-install. usage: on-workbox.sh install|check|undo MACHINE
set -euo pipefail
C=$HOME/.config/homelab B=$HOME/.local/bin S=$HOME/.config/systemd/user BAD=0
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
units() {
  printf '[Unit]\nDescription=Send homelab requests and fetch their state\n\n[Service]\nType=oneshot\nEnvironment=PATH=%%h/.local/bin:/usr/local/bin:/usr/bin:/bin\nExecStart=%%h/.local/bin/homelab sync\nTimeoutStartSec=900\n' >homelab-sync.service
  printf '[Unit]\nDescription=Send homelab requests and fetch their state\n\n[Timer]\nOnActiveSec=10\nOnUnitInactiveSec=120\n\n[Install]\nWantedBy=timers.target\n' >homelab-sync.timer
}
same() { if cmp -s "$1" "$2"; then echo "ok       $2"; else echo "differs  $2"; BAD=1; fi; }
need() { if eval "$2" >/dev/null 2>&1; then echo "ok       $1"; else echo "NOT ok   $1"; BAD=1; fi; }
units
case $1 in
  install)
    mkdir -p "$B" "$S" "$HOME/.config"; install -d -m 700 "$C"
    [ -s "$C/desk_key" ] || ssh-keygen -q -t ed25519 -N '' -C "$2 desk" -f "$C/desk_key"
    install -m 755 homelab "$B/homelab"; install -m 600 ssh_config known_hosts "$C/"; install -m 644 homelab-sync.service homelab-sync.timer "$S/"
    systemctl --user daemon-reload; systemctl --user -q enable homelab-sync.timer; systemctl --user restart homelab-sync.timer
    echo "installed. Put this public key in the settings as machines.$2.desk_key, then run tools/desk/install:"; cut -d' ' -f1-2 "$C/desk_key.pub";;
  check)
    same homelab "$B/homelab"; for f in ssh_config known_hosts; do same $f "$C/$f"; done; for f in service timer; do same homelab-sync.$f "$S/homelab-sync.$f"; done
    need "the key is readable by this user alone" '[ "$(stat -c %a "$C/desk_key")" = 600 ]'
    need "the timer runs" 'systemctl --user -q is-active homelab-sync.timer'
    need "the desk answers" "printf '{\"do\":\"get\",\"ids\":[]}\n' | ssh -F '$C/ssh_config' desk | grep -q '\"ok\": true'";;
  undo)
    systemctl --user disable --now homelab-sync.timer 2>/dev/null || true
    rm -f "$B/homelab" "$S/homelab-sync.service" "$S/homelab-sync.timer" "$C/ssh_config" "$C/known_hosts" "$C/desk_key" "$C/desk_key.pub"; systemctl --user daemon-reload
    echo "removed. Also take machines.$2.desk_key out of the settings and run tools/desk/install";;
esac
exit $BAD
