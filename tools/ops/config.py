#!/usr/bin/env python3
"""Turn the private settings file into what vm-ops-01 needs. Used by the installers; runs on the owner's Mac.

  config.py ops          /etc/ops/homelab.json: addresses, names and numbers for ops-apply and pve-read
  config.py desk         /etc/ops/desk.json: which project lives on which machine and what it may ask for
  config.py keys CMD     the desk's key list: one locked line per machine, running `CMD MACHINE`
  config.py get a.b      one value

Optional settings, with what is used without them:
  lan                    home network; the /24 of the gateway
  ops.workbox            {"node", "template", "storage", "vmids": [first, last]}; the lab's node, template and storage, 120-149
  ops.squad_repo         "owner/name" of the squad repository; without it vm-home refuses
  ops.squad_host         the machine squad-release tests on
  ops.reserved_names     more names vm-create must refuse
"""
import ipaddress, json, os, pathlib, re, sys
NAME, ID = r"[a-z][a-z0-9-]{1,40}", range(100, 10**9)
KEY = r"ssh-ed25519 [A-Za-z0-9+/]{68}"

def stop(m): sys.exit(f"settings: {m}")
def load():
    p = pathlib.Path(os.environ.get("HOMELAB_SETTINGS", "~/.config/homelab/settings.json")).expanduser()
    try: return json.loads(p.read_text())
    except FileNotFoundError: stop(f"{p} is missing; tools/settings.example.json shows how it looks")
def get(s, path, rx=None, default=None):
    v = s
    for k in path.split("."): v = v.get(k) if isinstance(v, dict) else None
    if v is None: v = default
    if v is None: stop(f"{path} is missing")
    if rx and not re.fullmatch(rx, str(v)): stop(f"bad {path}")
    return v
def number(v, path):
    if type(v) is not int or v not in ID: stop(f"bad {path}")
    return v

def ops(s):
    lab = {"vmid": number(get(s, "lab.vmid"), "lab.vmid"), "name": get(s, "lab.name", NAME), "pool": get(s, "lab.pool", NAME)}
    hosts = [str(ipaddress.ip_address(h)) for h in get(s, "ops.api_hosts")] or stop("ops.api_hosts is empty")
    w = s["ops"].get("workbox", {}); ids = [number(i, "ops.workbox.vmids") for i in w.get("vmids", [120, 149])]
    if len(ids) != 2 or ids[0] > ids[1]: stop("bad ops.workbox.vmids")
    keep = {number(i, "ops.protected") for i in get(s, "ops.protected")} | {number(get(s, "ops.vmid"), "ops.vmid")}
    if lab["vmid"] in keep: stop("the lab VM is on the protected list")
    return {"user": get(s, "ops.user", r"[a-z][a-z0-9_-]{0,30}"), "api_hosts": hosts, "protected": sorted(keep), "lab": lab,
            "tailnet": get(s, "tailnet", r"[a-z0-9.-]+"),
            "lan": str(ipaddress.ip_network(s.get("lan") or get(s, "gateway") + "/24", strict=False)),
            "lan_ipv6_prefix": str(ipaddress.ip_network(get(s, "lan_ipv6_prefix"))),
            "squad_repo": get(s, "ops.squad_repo", r"([\w-]+/[\w.-]+)?", ""),
            "reserved_names": sorted({get(s, "ops.name", NAME), lab["name"], *s.get("machines", {}), *s["ops"].get("reserved_names", [])}),
            "workbox": {"node": get(s, "ops.workbox.node", NAME, get(s, "lab.node")), "storage": get(s, "ops.workbox.storage", NAME, get(s, "lab.storage")),
                        "template": number(w.get("template", s["lab"].get("template")), "ops.workbox.template"), "vmids": ids}}

def desk(s):
    m = {n: {"projects": v.get("projects", [])} for n, v in s.get("machines", {}).items()}
    p = {n: {"may": v.get("may", [])} for n, v in get(s, "projects").items()}
    for n in [*m, *p]:
        if not re.fullmatch(NAME, n): stop(f"bad name {n!r}")
    for n, v in m.items():
        if set(v["projects"]) - set(p): stop(f"machine {n} has a project that is not in the settings")
    for n, v in p.items():
        if set(v["may"]) - {"ask", "deploy", "test-on-homelab"}: stop(f"project {n} may ask for something unknown")
    return {"machines": m, "projects": p}

def keys(s, cmd):
    desk(s); seen = {}; out = []
    for n, v in sorted(s.get("machines", {}).items()):
        if not v.get("desk_key"): continue
        k = " ".join(v["desk_key"].split()[:2])
        if not re.fullmatch(KEY, k): stop(f"bad desk_key of {n}; it must be the public ssh-ed25519 key")
        if k in seen: stop(f"{n} and {seen[k]} have the same desk_key")
        seen[k] = n; out.append(f'restrict,command="{cmd} {n}" {k} {n}\n')
    return "".join(out)

if __name__ == "__main__":
    a = sys.argv[1:]
    try:
        if a == ["ops"]: print(json.dumps(ops(load()), indent=1))
        elif a == ["desk"]: print(json.dumps(desk(load()), indent=1))
        elif len(a) == 2 and a[0] == "keys": sys.stdout.write(keys(load(), a[1]))
        elif len(a) == 2 and a[0] == "get": print(get(load(), a[1]))
        else: sys.exit(__doc__)
    except (ValueError, AttributeError, TypeError, KeyError) as e: stop(f"not readable: {type(e).__name__}: {e}")
