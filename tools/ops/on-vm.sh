#!/bin/bash
# Runs as root on the ops VM, sent by tools/ops/install. usage: on-vm.sh install|check|undo
set -euo pipefail
NAME=ops PATHS=(/usr/local/bin/ops-apply /usr/local/bin/ops /usr/local/bin/pve-read /usr/local/lib/ops-apply) CONFIG=(/etc/ops/homelab.json)
. ./on-vm-lib.sh
L=/usr/local/lib/ops-apply U=$(python3 -c 'import json; print(json.load(open("homelab.json"))["user"])')
rule() { sudo -l -U "$U" 2>/dev/null | grep -Eq '\(opsbroker\) NOPASSWD: /usr/local/bin/ops-apply$'; }

accounts() {  # only what is missing; tokens are never touched
  id "$U" >/dev/null
  id opsbroker >/dev/null 2>&1 || useradd -r -m -d /var/lib/opsbroker -s /usr/sbin/nologin opsbroker
  [ -d /etc/ops ] || install -d -o root -g opsbroker -m 751 /etc/ops
  chmod o+x /etc/ops  # homelab.json and desk.json are readable by name; the tokens stay readable by opsbroker alone
  [ -d /var/lib/ops-approvals ] || install -d -o root -g opsbroker -m 750 /var/lib/ops-approvals
  [ -d /var/log/ops-apply ] || install -d -m 755 /var/log/ops-apply
  [ -e /var/log/ops-apply/ops-apply.log ] || { install -o root -g opsbroker -m 664 /dev/null /var/log/ops-apply/ops-apply.log; chattr +a /var/log/ops-apply/ops-apply.log 2>/dev/null || say "note: the log could not be made append-only"; }
  rule || { echo "$U ALL=(opsbroker) NOPASSWD: /usr/local/bin/ops-apply" >sudo.new; visudo -cqf sudo.new; install -o root -g root -m 440 sudo.new /etc/sudoers.d/ops-apply; }
}
files() {
  install -d -o root -g root -m 755 $L $L/guest; rm -f $L/guest/*
  install -o root -g root -m 644 newvm.py $L/newvm.py; install -o root -g root -m 644 guest/* $L/guest/
  install -o root -g root -m 755 ops pve-read ops-apply /usr/local/bin/
  configs
}
configs() { install -o root -g root -m 644 homelab.json /etc/ops/homelab.json; }
check() {
  BAD=0; local f
  for f in ops ops-apply pve-read; do same $f /usr/local/bin/$f; done
  same newvm.py $L/newvm.py; for f in guest/*; do same $f $L/$f; done; same homelab.json /etc/ops/homelab.json
  need "$U may run ops-apply as opsbroker, and nothing else as that user" rule
  need "$U cannot write the tools or the settings" "! runuser -u $U -- sh -c '[ -w /usr/local/bin/ops-apply ] || [ -w $L/newvm.py ] || [ -w /etc/ops/homelab.json ] || [ -w /etc/ops ]'"
  for f in write.token read.token vm-ssh-keys.pub tailscale-oauth.json squad-release.token allowed_signers; do
    need "/etc/ops/$f is there, readable by opsbroker alone" "[ -s /etc/ops/$f ] && [ \"\$(stat -c '%a %U' /etc/ops/$f)\" = '400 opsbroker' ]"; done
  need "no other file in /etc/ops can be read by everyone" "[ -z \"\$(find /etc/ops -type f -perm /o+r ! -name homelab.json)\" ]"
  need "ops answers" "runuser -u $U -- ops --help"
  return $BAD
}
case $1 in
  install) accounts; backup; files; say "installed: ops, ops-apply, pve-read";;
  check) check;;
  undo) restore;;
  *) exit 2;;
esac
