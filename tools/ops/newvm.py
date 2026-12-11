"""New workboxes for ops-apply: vm-create and vm-home (README, "New workboxes").

They make an empty workbox. Projects and their tasks are added later, on the workbox itself, not from here.
Each action can be run again and continues where it stopped; each takes --check, which changes nothing.
They act only on VMs that were created here from an approved plan. They reach a VM through the Proxmox guest agent with the
fixed scripts in guest/; there is no action that takes a command. Secrets go to a script on stdin, never in arguments,
output or the log. ops-apply loads this file and passes itself in as `core` (API, log, pending requests).
"""
import base64
import fcntl
import json
import os
import re
import shlex
import time
import urllib.error
import urllib.parse
import urllib.request

GUEST_DIR = "/usr/local/lib/ops-apply/guest"
VMS_DIR = "/var/lib/opsbroker/vms"
SSH_KEYS = "/etc/ops/vm-ssh-keys.pub"            # public keys of the owner's devices
TS_CLIENT = "/etc/ops/tailscale-oauth.json"      # {"id": ..., "secret": ...}: auth keys for tag:workbox only
RELEASE_TOKEN = "/etc/ops/squad-release.token"   # read-only GitHub token, squad repository only
ALLOWED_SIGNERS = "/etc/ops/allowed_signers"     # public half of the owner's release signing key
READ_TOKEN = "/etc/ops/read.token"               # audit-only Proxmox token, for the node memory check

MAX_VMS, MAX_MEMORY, MAX_CORES, MAX_DISK = 3, 16384, 8, 120
NODE_RESERVE = 4096                              # MiB the node keeps free
TAG = "tag:workbox"

SPEC = {
    "purpose": (r"^(?!.*  )[A-Za-z0-9][A-Za-z0-9 .,()/-]{2,79}\Z", None),  # one line of plain words, shown for approval
    "cores": (r"^[1-9]$", "4"), "memory": (r"^[1-9][0-9]{3,4}$", "8192"), "disk": (r"^[1-9][0-9]{1,2}$", "60"),
}
RE_VM = re.compile(r"^[a-z][a-z0-9-]{1,30}[a-z0-9]$")

# The firewall rule set of every workbox, top to bottom. No ipfilter: these VMs have no reserved address, and a changed lease would cut them off.
LAN_BLOCK = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10", "224.0.0.0/4", "fc00::/7"]  # + the home IPv6 prefix
FW_OPTIONS = {"enable": 1, "policy_in": "DROP", "policy_out": "ACCEPT", "macfilter": 1, "ipfilter": 0, "dhcp": 1, "ndp": 1, "radv": 0}
FW_RULES = [
    {"type": "in", "action": "ACCEPT", "source": None, "proto": "tcp", "dport": "22", "comment": "LAN SSH administration"},
    {"type": "in", "action": "ACCEPT", "proto": "udp", "dport": "41641", "comment": "Tailscale direct connections"},
    {"type": "in", "action": "ACCEPT", "proto": "icmp"},
    {"type": "in", "action": "ACCEPT", "proto": "ipv6-icmp"},
    {"type": "out", "action": "DROP", "dest": "+lan_block", "comment": "no LAN, private or multicast destinations"},
    {"type": "out", "action": "DROP", "proto": "tcp", "dest": "fe80::/10", "comment": "no TCP to link-local"},
    {"type": "out", "action": "DROP", "proto": "udp", "dest": "fe80::/10"},
    {"type": "out", "action": "DROP", "proto": "udp", "dest": "ff00::/8"},
]
AGENT_WAIT, SCRIPT_WAIT, POLL = 420, 2400, 3
core = None  # the ops-apply module


def configure(c):
    """The owner's own values, from /etc/ops/homelab.json."""
    global TEMPLATE, NODE, STORAGE, VMIDS, TAILNET, USER, REPO, RESERVED
    w = c["workbox"]
    TEMPLATE, NODE, STORAGE, VMIDS = w["template"], w["node"], w["storage"], range(w["vmids"][0], w["vmids"][1] + 1)
    TAILNET, USER, REPO, RESERVED = c["tailnet"], c["user"], c["squad_repo"], set(c["reserved_names"])
    LAN_BLOCK.append(c["lan_ipv6_prefix"])
    FW_RULES[0]["source"] = c["lan"]


def Err(msg):
    return core.OpsError(msg)


def say(msg):
    print(msg, flush=True)


# ---- plan and record -----------------------------------------------------

def parse_plan(name, items):
    """(arguments of the approval request, values). The same words always give the same arguments."""
    if not RE_VM.fullmatch(name) or name in RESERVED:
        raise Err(f"bad or reserved VM name {name!r} (3-32 of a-z 0-9 -)")
    kv = core.kv(items, {k: v[0] for k, v in SPEC.items()})
    if "purpose" not in kv:
        raise Err('purpose="WHAT IT IS FOR" is required')
    v = {k: kv.get(k, d) for k, (_, d) in SPEC.items()}
    for key, cap, unit in (("cores", MAX_CORES, "cores"), ("memory", MAX_MEMORY, "MiB"), ("disk", MAX_DISK, "GiB")):
        if int(v[key]) > cap:
            raise Err(f"{key}={v[key]} is over the limit of {cap} {unit}")
    if int(v["memory"]) < 2048 or int(v["disk"]) < 20:
        raise Err("the smallest workbox is memory=2048 disk=20")
    return [name] + [f"{k}={v[k]}" for k in sorted(v)], v


def record_path(name):
    return os.path.join(VMS_DIR, name + ".json")


def load_record(name):
    if not RE_VM.fullmatch(name):
        raise Err(f"bad VM name {name!r}")
    try:
        with open(record_path(name)) as f:
            return json.load(f)
    except FileNotFoundError:
        return None


def save_record(rec):
    os.makedirs(VMS_DIR, mode=0o700, exist_ok=True)
    tmp = record_path(rec["name"]) + ".tmp"
    with open(tmp, "w") as f:
        json.dump(rec, f, indent=1)
    os.replace(tmp, record_path(rec["name"]))


def done(rec, stage):
    rec["stages"][stage] = int(time.time())
    save_record(rec)


def members():
    """Managed VMs without templates: {vmid: guest}."""
    return {i: g for i, g in core.pool_guests().items() if not g.get("template")}


def check_capacity(memory):
    live = members()
    if len(live) >= MAX_VMS:
        raise Err(f"pool {core.POOL} already has {len(live)} VMs (limit {MAX_VMS}); remove one first")
    res = core.api("GET", "/cluster/resources", token_file=READ_TOKEN) or []
    node = [r for r in res if r.get("type") == "node" and r.get("node") == NODE]
    if not node or not node[0].get("maxmem"):
        raise Err(f"cannot read the memory of {NODE}; is {READ_TOKEN} in place?")
    total = node[0]["maxmem"] // 2**20
    used = sum(r.get("maxmem", 0) for r in res if r.get("type") in ("qemu", "lxc") and r.get("node") == NODE
               and not r.get("template") and (r.get("status") == "running" or r.get("vmid") in live)) // 2**20
    if used + memory + NODE_RESERVE > total:
        raise Err(f"{NODE} has {total} MiB, {used} MiB given to VMs; {memory} MiB more would leave less than {NODE_RESERVE} MiB free")


def template_ready():
    t = core.pool_guests().get(TEMPLATE)
    if not t or not t.get("template"):
        raise Err(f"template {TEMPLATE} is not in pool {core.POOL} (README, one-time step 3)")
    if t.get("node") != NODE:
        raise Err(f"template {TEMPLATE} is on {t.get('node')}, expected {NODE}")


def need_files(*paths):
    for p in paths:
        if not os.path.isfile(p):
            raise Err(f"{p} is missing (README, one-time steps)")


def plan_lines(args):
    """What the owner sees and approves."""
    pargs, v = parse_plan(args[0], args[1:])
    if pargs != args:
        raise Err("the request is not a plan this version makes; refusing")
    return [f"make a new workbox: {args[0]} on {NODE}", f"for:       \"{v['purpose']}\"",
            f"size:      {v['cores']} cores, {int(v['memory']) / 1024:g} GiB memory, {v['disk']} GiB disk"]


# ---- tool 1: vm-create ----------------------------------------------------

def vm_create(args, check):
    """vm-create NAME purpose="WHAT IT IS FOR" [cores= memory= disk=]"""
    if not args:
        raise Err('usage: vm-create NAME purpose="WHAT IT IS FOR" [cores=4] [memory=8192] [disk=60]')
    name, rec = args[0], load_record(args[0])
    if rec:
        if len(args) > 1 and parse_plan(name, args[1:])[0] != rec["args"]:
            raise Err(f"{name} already exists with another approved plan; a different plan needs a new name")
        if rec["stages"].get("create"):
            say(f"{name} is already created (VM {rec['vmid']}); nothing to do")
            return "OK"
        if check:
            say(f"{name} is approved and partly created; run vm-create {name} to continue")
            return "OK"
        return build(rec)
    reqs = [r for r in core.pending_requests() if r["action"] == "vm-create" and r["args"][0] == name]
    if len(args) == 1:
        if not reqs:
            raise Err(f'no plan for {name}; give at least purpose="WHAT IT IS FOR"')
        req = reqs[-1]
    else:
        pargs, v = parse_plan(name, args[1:])
        if name in {g.get("name") for g in core.pool_guests().values()}:
            raise Err(f"a VM named {name} is already in the pool and was not made by this tool")
        template_ready()
        check_capacity(int(v["memory"]))
        say("Plan:")
        for line in plan_lines(pargs):
            say("  " + line)
        if check:
            say("check only: nothing was requested or created")
            return "OK"
        same = [r for r in reqs if r["args"] == pargs]
        req = same[-1] if same else core.new_request("vm-create", pargs, plan_lines(pargs))
    if not core.approved(req["id"]):
        say(f"PENDING APPROVAL: request {req['id']}")
        say(f"Ask the owner to approve it on the Mac:  ops-approve {req['id']}")
        say(f"Then run:  ops vm-create {name}")
        return "PENDING"
    core.a_run([req["id"]])  # checks owner, age, hash and single use, then calls start_approved
    return "OK"


def start_approved(args, req):
    """Runs only from `run`, after the approval was verified."""
    name = args[0]
    pargs, v = parse_plan(name, args[1:])
    if pargs != args:
        raise Err("the request is not a plan this version makes; refusing")
    if load_record(name):
        raise Err(f"{name} already has a record")
    template_ready()
    check_capacity(int(v["memory"]))
    rec = {"name": name, "args": args, "plan": v, "request": req["id"], "vmid": None, "stages": {}}
    save_record(rec)
    return build(rec)


def marker(rec):
    return f"workbox {rec['name']}; plan {rec['request']}; made by ops-apply"


def taken(vmid):
    try:
        core.api("GET", "/cluster/nextid", {"vmid": vmid})
        return False
    except core.OpsError as e:
        if "HTTP 400" not in str(e):
            raise
        return True


def free_vmid():
    for i in VMIDS:
        if not taken(i):
            return i
    raise Err(f"no free VM number in {VMIDS.start}-{VMIDS.stop - 1}")


def qemu(rec, path=""):
    return f"/nodes/{NODE}/qemu/{rec['vmid']}{path}"


def own_guest(rec, missing_ok=False):
    """The pool VM of this record, checked by the marker in its description; never another VM with the same number."""
    g = core.pool_guests().get(rec["vmid"] or 0)
    if not g:
        if missing_ok:
            return None
        raise Err(f"VM {rec['vmid']} ({rec['name']}) is not in pool {core.POOL}; was it removed?")
    cfg = core.api("GET", qemu(rec, "/config"))
    if marker(rec) not in urllib.parse.unquote(cfg.get("description") or ""):
        raise Err(f"VM {rec['vmid']} was not made from this plan; refusing to touch it")
    return {**g, "config": cfg}


def ok(result, what):
    if result != "OK" and not str(result).startswith("WARNINGS"):
        raise Err(f"{what} failed: {result}")


def disk_gib(cfg):
    m = re.search(r"size=(\d+)([MGT])", cfg.get("scsi0", ""))
    if not m:
        raise Err("the VM has no readable scsi0 disk")
    return int(m[1]) * {"M": 1 / 1024, "G": 1, "T": 1024}[m[2]]


def build(rec):
    v, name = rec["plan"], rec["name"]
    need_files(SSH_KEYS, TS_CLIENT)
    if not rec["vmid"]:
        rec["vmid"] = free_vmid()
        save_record(rec)
    g = own_guest(rec, missing_ok=True)
    if not g:
        if taken(rec["vmid"]):
            raise Err(f"VM {rec['vmid']} exists but is not ready; if the copy is still running, try again in a few minutes")
        say(f"copying the template to VM {rec['vmid']}")
        ok(core.run_task(NODE, "POST", f"/nodes/{NODE}/qemu/{TEMPLATE}/clone",
                         {"newid": rec["vmid"], "name": name, "pool": core.POOL, "full": "1", "storage": STORAGE,
                          "description": marker(rec)}), "the copy")
        g = own_guest(rec)
    if g["config"].get("lock"):
        raise Err(f"VM {rec['vmid']} is busy ({g['config']['lock']}); try again in a few minutes")
    running = g.get("status") == "running"
    firewall(rec, fix=not running)
    if not rec.get("firewall"):
        rec["firewall"] = True  # from here on `ops start` is allowed too
        save_record(rec)
    if not running:
        with open(SSH_KEYS) as f:
            keys = "\n".join(x.strip() for x in f if x.strip() and not x.startswith("#"))
        if not keys or "PRIVATE" in keys:
            raise Err(f"{SSH_KEYS} must hold public keys only")
        core.api("PUT", qemu(rec, "/config"), {
            "cores": v["cores"], "memory": v["memory"], "balloon": "0", "onboot": "1", "agent": "enabled=1", "ciuser": USER,
            "ipconfig0": "ip=dhcp", "sshkeys": urllib.parse.quote(keys, safe="")})  # Proxmox wants the keys URL-encoded once more
        if disk_gib(g["config"]) < int(v["disk"]):
            ok(core.run_task(NODE, "PUT", qemu(rec, "/resize"), {"disk": "scsi0", "size": f"{v['disk']}G"}), "growing the disk")
        say("starting the VM")
        ok(core.run_task(NODE, "POST", qemu(rec, "/status/start")), "the start")
    wait_agent(rec)
    say("installing base software, Tailscale and Herdr (several minutes)")
    out = guest_script(rec, "vm-create.sh", {"VM_NAME": name, "STEP": "base"})
    if "tailscale=up" not in out:
        out = guest_script(rec, "vm-create.sh", {"VM_NAME": name, "STEP": "join", "TS_TAG": TAG, "TS_KEY": tailscale_key(name)})
    if "tailscale=up" not in out:
        raise Err("the VM did not join Tailscale")
    m = re.search(r"^hostname=(\S+)$", out, re.M)
    if not m or m[1] != name:
        raise Err(f"the VM joined Tailscale as {m[1] if m else '?'}, not {name}; remove the old device with that name in the Tailscale console")
    done(rec, "create")
    say(f"{name} is ready: {USER}@{name}.{TAILNET}\nNext: vm-home {name}")
    return "OK"


def firewall(rec, fix=True):
    """Write the fixed rules, then read them back. The VM is not started unless they match."""
    base = qemu(rec, "/firewall")
    if fix:
        sets = {s["name"] for s in core.api("GET", base + "/ipset") or []}
        if "lan_block" not in sets:
            core.api("POST", base + "/ipset", {"name": "lan_block"})
        have = {x["cidr"] for x in core.api("GET", base + "/ipset/lan_block") or []}
        for c in LAN_BLOCK:
            if c not in have:
                core.api("POST", base + "/ipset/lan_block", {"cidr": c})
        if not rules_match(core.api("GET", base + "/rules") or []):
            for r in sorted((r["pos"] for r in core.api("GET", base + "/rules") or []), reverse=True):
                core.api("DELETE", f"{base}/rules/{r}")
            for r in reversed(FW_RULES):  # Proxmox adds each new rule at the top
                core.api("POST", base + "/rules", {**r, "enable": 1})
        core.api("PUT", base + "/options", FW_OPTIONS)
    opts = core.api("GET", base + "/options") or {}
    have = {x["cidr"] for x in core.api("GET", base + "/ipset/lan_block") or [] if not x.get("nomatch")}
    net = own_guest(rec)["config"].get("net0", "")
    bad = [k for k, val in FW_OPTIONS.items() if str(opts.get(k, {"macfilter": 1, "ipfilter": 0, "ndp": 1, "radv": 0}.get(k))) != str(val)]
    if bad or have != set(LAN_BLOCK) or not rules_match(core.api("GET", base + "/rules") or []) or "firewall=1" not in net:
        raise Err(f"the firewall of VM {rec['vmid']} does not match the fixed rules; stopping")
    say("firewall: matches the fixed rules")


def rules_match(rules):
    keys = ("type", "action", "source", "dest", "proto", "dport")
    got = [{k: str(r[k]) for k in keys if r.get(k)} for r in sorted(rules, key=lambda r: r["pos"])]
    return got == [{k: r[k] for k in keys if k in r} for r in FW_RULES] and all(int(r.get("enable", 0)) == 1 for r in rules)


def tailscale_key(name):
    """A one-time key, valid ten minutes, for one device with the workbox tag."""
    with open(TS_CLIENT) as f:
        c = json.load(f)
    tok = http_json("https://api.tailscale.com/api/v2/oauth/token",
                    urllib.parse.urlencode({"client_id": c["id"], "client_secret": c["secret"]}).encode(), {})["access_token"]
    body = {"capabilities": {"devices": {"create": {"reusable": False, "ephemeral": False, "preauthorized": True, "tags": [TAG]}}},
            "expirySeconds": 600, "description": f"ops-apply {name}"}
    return http_json("https://api.tailscale.com/api/v2/tailnet/-/keys", json.dumps(body).encode(),
                     {"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})["key"]


def http_json(url, data, headers):
    try:
        with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=headers, method="POST"), timeout=30) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        raise Err(f"Tailscale refused the request: HTTP {e.code}")
    except (urllib.error.URLError, OSError) as e:
        raise Err(f"cannot reach Tailscale: {getattr(e, 'reason', e)}")


# ---- working inside the VM -------------------------------------------------

def wait_agent(rec):
    t0 = time.time()
    while True:
        try:
            core.api("POST", qemu(rec, "/agent/ping"))
            return
        except core.OpsError as e:
            if "HTTP 403" in str(e):
                raise Err("the write token may not use the guest agent yet (README, one-time step 2)")
            if time.time() - t0 > AGENT_WAIT:
                raise Err(f"the VM did not answer within {AGENT_WAIT // 60} minutes")
            time.sleep(POLL)


def guest_script(rec, script, values, files=()):
    """Run one fixed script as root in the VM. `values` and `files` travel on stdin as shell assignments before the script."""
    body = ""
    for part in ("common.sh", script):
        with open(os.path.join(GUEST_DIR, part)) as f:
            body += f.read()
    head = "".join(f"{k}={shlex.quote(str(val))}\n" for k, val in values.items())
    head += f"U={shlex.quote(USER)}\n"
    for var, path in files:
        with open(path) as f:
            head += f"{var}={shlex.quote(f.read().strip())}\n"
    data = head + body
    if len(data.encode()) > 65000:
        raise Err(f"{script} with its input is too large for the guest agent")
    pid = core.api("POST", qemu(rec, "/agent/exec"), {"command": ["/bin/bash", "-s"], "input-data": data})["pid"]
    t0, misses = time.time(), 0
    while True:
        time.sleep(POLL)
        try:
            st = core.api("GET", qemu(rec, "/agent/exec-status"), {"pid": pid})
            misses = 0
        except core.OpsError:
            misses += 1
            if misses > 20:
                raise Err(f"lost contact with {rec['name']} during {script}; run the same command again")
            continue
        if st.get("exited"):
            break
        if time.time() - t0 > SCRIPT_WAIT:
            raise Err(f"{script} is still running after {SCRIPT_WAIT // 60} minutes; run the same command again later")
    out, err = clean(st.get("out-data")), clean(st.get("err-data"))
    if st.get("exitcode") != 0:
        raise Err((err.strip().splitlines() or [f"{script} failed (exit {st.get('exitcode')}); log in the VM: /var/log/ops-newvm.log"])[-1][:400])
    for line in out.splitlines():
        if line.startswith("ok "):
            say("  " + line)
    return out


def clean(text):
    """Guest output is untrusted: no terminal control codes."""
    return "".join(c for c in (text or "") if c == "\n" or c.isprintable())


def ready(name, before, stage):
    rec = load_record(name)
    if not rec:
        raise Err(f"no approved VM named {name}; start with vm-create")
    if not rec["stages"].get(before[0]):
        raise Err(f"{before[1]} has not finished for {name}; run it first")
    g = own_guest(rec)
    if g.get("status") != "running":
        raise Err(f"{name} is not running; start it with: ops start {rec['vmid']}")
    return rec


def one_name(args, usage):
    if len(args) != 1:
        raise Err(f"usage: {usage}")
    return args[0]


# ---- tool 2: vm-home --------------------------------------------------------

def vm_home(args, check):
    """vm-home NAME: the latest signed squad release, the agent folder from its template, Claude Code, Codex, gh, browser."""
    rec = ready(one_name(args, "vm-home NAME"), ("create", "vm-create"), "home")
    need_files(RELEASE_TOKEN, ALLOWED_SIGNERS)
    if not REPO:
        raise Err("ops.squad_repo is missing in the owner's settings")
    with open(os.path.join(GUEST_DIR, "agent-browser"), "rb") as f:
        browser = base64.b64encode(f.read()).decode()
    guest_script(rec, "vm-home.sh", {"CHECK": int(check), "VM_NAME": rec["name"], "AGENT_BROWSER": browser, "REPO": f"https://github.com/{REPO}.git"},
                 [("RELEASE_TOKEN", RELEASE_TOKEN), ("SIGNERS", ALLOWED_SIGNERS)])
    if not check:
        done(rec, "home")
        say(f"The workbox is ready. Next, on the Mac:  vm-connect {rec['name']}")
    return "OK"


def vm_list(args, check):
    """vm-list: workboxes made here and how far each one is."""
    names = sorted(f[:-5] for f in os.listdir(VMS_DIR) if f.endswith(".json")) if os.path.isdir(VMS_DIR) else []
    for n in names:
        rec = load_record(n)
        say(f"{n}\tVM {rec['vmid']}\t{rec['plan']['purpose']}\tdone: {', '.join(rec['stages']) or 'approved only'}")
    if not names:
        say("no workboxes")
    return "OK"


def guard(action, args):
    """The older ops-apply actions may not go around the plan: no copies or edits of the template, and a workbox keeps
    the name and marker it was approved with and stays inside the size limits."""
    if not args:
        return
    if args[0] == str(TEMPLATE) and action in ("clone", "set", "grow-disk", "snapshot", "start"):
        raise Err(f"VM {TEMPLATE} is the workbox template; use vm-create (the owner approves the plan)")
    if action == "clone" and len(args) > 1 and args[1].isdigit() and int(args[1]) in VMIDS or \
            action == "create" and args[0].isdigit() and int(args[0]) in VMIDS:
        raise Err(f"VM numbers {VMIDS.start}-{VMIDS.stop - 1} are kept for vm-create")
    if action in ("start", "reboot") and args[0].isdigit() and int(args[0]) in VMIDS:
        recs = [load_record(f[:-5]) for f in os.listdir(VMS_DIR) if f.endswith(".json")] if os.path.isdir(VMS_DIR) else []
        if not any(str(r["vmid"]) == args[0] and r.get("firewall") for r in recs):
            raise Err(f"VM {args[0]} has no checked firewall yet; run vm-create again, it starts the VM")
    if action == "set" and args[0].isdigit() and int(args[0]) in VMIDS:
        v = core.kv(args[1:], core.SET_KEYS)
        if "name" in v or "description" in v:
            raise Err("a workbox keeps its approved name and description")
        if int(v.get("memory", 0)) > MAX_MEMORY or int(v.get("cores", 0)) > MAX_CORES:
            raise Err(f"a workbox may have at most {MAX_CORES} cores and {MAX_MEMORY} MiB")


def forget(vmid):
    """After an approved destroy, so the name can be used again."""
    if os.path.isdir(VMS_DIR):
        for f in os.listdir(VMS_DIR):
            if f.endswith(".json") and str((load_record(f[:-5]) or {}).get("vmid")) == str(vmid):
                os.remove(os.path.join(VMS_DIR, f))


ACTIONS = {"vm-create": vm_create, "vm-home": vm_home, "vm-list": vm_list}


def main(action, args):
    """Entry from ops-apply: --check, one run at a time."""
    check = "--check" in args
    args = [a for a in args if a != "--check"]
    os.makedirs(VMS_DIR, mode=0o700, exist_ok=True)
    with open(os.path.join(VMS_DIR, ".lock"), "w") as lock:
        if not check and action != "vm-list":
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                raise Err("another vm- tool is running; wait for it to finish")
        return ACTIONS[action](args, check)
