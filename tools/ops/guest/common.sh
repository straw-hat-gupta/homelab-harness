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
