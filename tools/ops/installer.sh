# Shared by the two installers (tools/ops/install, tools/desk/install), which run on the owner's Mac.
# They reach the ops VM as root through the Proxmox guest agent, not through a login on the VM.
CFG="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.py"
die() { echo "$(basename "$(dirname "$0")")/$(basename "$0"): $*" >&2; exit 1; }
cfg() { python3 "$CFG" get "$1"; }
VMID=$(cfg ops.vmid); PVE=$(cfg proxmox_ssh); OPS=$(cfg ops.name)
[[ $VMID =~ ^[0-9]+$ && $PVE =~ ^[a-z][a-z0-9.-]*$ && $OPS =~ ^[a-z][a-z0-9-]*$ ]] || die "bad ops.vmid, ops.name or proxmox_ssh in the settings"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

find_node() {
  NODE=$(ssh -n -o BatchMode=yes -o ConnectTimeout=8 "$PVE" "pvesh get /cluster/resources --type vm --output-format json" |
    python3 -c 'import json,sys; print(next((r["node"] for r in json.load(sys.stdin) if r.get("vmid")==int(sys.argv[1]) and r.get("name")==sys.argv[2]), ""))' "$VMID" "$OPS") || die "cannot ask Proxmox"
  [[ $NODE =~ ^[a-z][a-z0-9-]+$ ]] || die "VM $VMID is not called $OPS in Proxmox; check the settings"
}
on_vm() {  # unpack $T on the VM and run its on-vm.sh as root: on_vm install|check|undo
  [[ -n ${NODE:-} ]] || find_node
  ssh -o BatchMode=yes "$NODE" "qm guest exec $VMID --pass-stdin 1 --timeout ${LIMIT:-180} -- bash -c $(printf %q "set -e; d=\$(mktemp -d); trap 'rm -rf \"\$d\"' EXIT; tar -xzf - -C \"\$d\"; chown -R root:root \"\$d\"; cd \"\$d\"; bash ./on-vm.sh $1 </dev/null")" \
    < <(COPYFILE_DISABLE=1 tar --no-xattrs -czf - -C "$T" .) |
    python3 -c 'import json,sys
d=json.load(sys.stdin); c=lambda t: "".join(x for x in t if x=="\n" or x.isprintable())
sys.stdout.write(c(d.get("out-data",""))); sys.stderr.write(c(d.get("err-data",""))); sys.exit(d.get("exitcode",1))'
}
