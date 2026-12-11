# Shared by the vm-*.sh scripts; ops-apply sends it first. Everything runs as root in the new VM.
# Each script is one function called with stdin closed, because bash reads the script itself from stdin.
set -euo pipefail
umask 022
LOG=/var/log/ops-newvm.log
H=/home/$U  # U comes from newvm.py
die() { echo "$*" >&2; exit 1; }
ok() { echo "ok $*"; }
quiet() {  # log the output; on failure show the command's first words and its last line
  "$@" >>"$LOG" 2>&1 || { [ "$1" = as_sam ] && shift; die "failed: $1 ${2:-}: $(tail -1 "$LOG" | cut -c1-250) (more in the VM: $LOG)"; }
}
as_sam() {
  runuser -u "$U" -- env -i HOME="$H" USER="$U" LOGNAME="$U" SHELL=/bin/bash LANG=C.UTF-8 \
    XDG_RUNTIME_DIR="/run/user/$(id -u "$U")" PATH="$H/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@"
}
jget() { python3 -c 'import json,sys
d=json.load(sys.stdin)
for k in sys.argv[1].split("."): d=d.get(k) if isinstance(d,dict) else None
print("" if d is None else d)' "$1"; }
only_one() {  # a request repeated by the network waits for the first one, then finds the work done
  touch "$LOG"; chmod 600 "$LOG"
  exec 9>/run/ops-newvm.lock; flock -w 2400 9 || die "another setup step is still running in this VM"
}
packages() {  # what agents and squad need on any machine, and the packages named here; skips what is there
  local apt="apt-get -o DPkg::Lock::Timeout=600 -y -q" need="" p
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
  install -d -m 0755 /etc/apt/keyrings
  if [ ! -s /etc/apt/sources.list.d/github-cli.list ]; then
    quiet curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" >/etc/apt/sources.list.d/github-cli.list
  fi
  for p in "$@" gh git jq ripgrep curl ca-certificates xz-utils python3-jsonschema python3-venv bubblewrap socat apparmor-utils apparmor-profiles libatomic1; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "ok installed" || need="$need $p"
  done
  if [ -n "$need" ]; then quiet $apt update; quiet $apt install --no-install-recommends $need; fi
  # Codex's sandbox needs this Ubuntu profile
  local prof=/usr/share/apparmor/extra-profiles/bwrap-userns-restrict
  if aa-enabled -q 2>/dev/null && [ -f "$prof" ] && [ ! -f /etc/apparmor.d/bwrap-userns-restrict ]; then
    cp "$prof" /etc/apparmor.d/; quiet apparmor_parser -r /etc/apparmor.d/bwrap-userns-restrict
  fi
}
