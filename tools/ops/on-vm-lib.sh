# Runs as root on the ops VM, from the unpacked folder: backup, compare and undo for a fixed list of files.
# The caller sets NAME, PATHS (every file or folder it installs) and calls these.
BACKUPS=/root/ops-backups/$NAME
say() { echo "$*"; }
backup() {  # keep what is there now, also that something is missing
  local b p; b=$BACKUPS/$(date -u +%Y%m%d-%H%M%S-%N); mkdir -p -m 700 /root/ops-backups "$BACKUPS" "$b"
  for p in "${PATHS[@]}"; do if [ -e "$p" ]; then echo "$p"; fi; done >"$b/had"
  tar -cpf "$b/files.tar" -P -T "$b/had"; say "the version before this is kept in $b"
}
restore() {  # back to the newest backup; run again to go one further back
  local b p; b=$(ls -d "$BACKUPS"/*/ 2>/dev/null | grep -v '\.undone/$' | tail -1) || true
  [ -n "$b" ] || { echo "nothing to undo" >&2; exit 1; }
  for p in "${PATHS[@]}"; do rm -rf "$p"; done
  tar -xpf "$b/files.tar" -P; mv "${b%/}" "${b%/}.undone"; say "restored ${b%/}"
}
same() {  # same FILE INSTALLED: part of --check
  if cmp -s "$1" "$2"; then say "ok       $2"; elif [ -e "$2" ]; then say "differs  $2"; BAD=1; else say "missing  $2"; BAD=1; fi
}
need() { if eval "$2" >/dev/null 2>&1; then say "ok       $1"; else say "NOT ok   $1"; BAD=1; fi; }
