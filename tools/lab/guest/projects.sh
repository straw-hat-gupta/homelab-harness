# Runs as root inside the lab VM. PROJECTS and MACHINES are JSON from the settings; the result always matches them.
set -euo pipefail
exec 3<<'PY'
import hashlib, json, os, ssl, subprocess, sys, tempfile
P, M = json.loads(os.environ["PROJECTS"]), json.loads(os.environ["MACHINES"])
def incus(*a, data=None, ok=False):
    r = subprocess.run(["incus", *a], input=data, capture_output=True, text=True, stdin=None if data else subprocess.DEVNULL)
    if r.returncode and not ok: sys.exit(f"incus {' '.join(a[:3])}: {r.stderr.strip()[-300:]}")
    return r.stdout
def q(method, path, data=None): return json.loads(incus("query", "-X", method, *(["-d", json.dumps(data)] if data is not None else []), path) or "null")
nets = {n["name"] for n in json.loads(incus("network", "list", "--format=json"))}
have = {p["name"] for p in q("GET", "/1.0/projects?recursion=1")}
for name, p in P.items():
    lim, net = p["lab"], "lab-" + hashlib.sha256(name.encode()).hexdigest()[:8]
    if net not in nets: incus("network", "create", net, "ipv6.address=none", "ipv4.nat=true")
    cfg = {"features.images": "true", "features.profiles": "true", "features.storage.volumes": "true", "restricted": "true",
           "restricted.containers.nesting": "allow", "restricted.networks.access": net, "restricted.virtual-machines.lowlevel": "block",
           "limits.virtual-machines": "0", "limits.containers": str(lim["containers"]), "limits.cpu": str(lim["cores"] * 2),
           "limits.memory": f"{lim['memory']}MiB", "limits.disk": f"{lim['disk']}GiB", "limits.processes": "8000"}
    if name not in have: q("POST", "/1.0/projects", {"name": name, "config": cfg})
    else: q("PUT", f"/1.0/projects/{name}", {"description": "", "config": cfg})
    # Project limits are sums, so every container starts with a share of its own.
    prof = {"description": "default test container", "config": {"limits.cpu": "1", "limits.memory": "1GiB", "limits.processes": "2000", "security.nesting": "true"},
            "devices": {"root": {"type": "disk", "path": "/", "pool": "tests", "size": "7GiB"}, "eth0": {"type": "nic", "network": net, "name": "eth0"}}}
    q("PUT", f"/1.0/profiles/default?project={name}", prof)
trusted = {c["name"]: c for c in q("GET", "/1.0/certificates?recursion=1")}
for name, m in M.items():
    pem = m["lab_certificate"].strip() + "\n"; fp = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()
    body = {"name": name, "type": "client", "restricted": True, "projects": sorted(x for x in m["projects"] if x in P)}
    old = trusted.pop(name, None)
    if old and old["fingerprint"] != fp: incus("config", "trust", "remove", old["fingerprint"]); old = None
    if old: q("PUT", f"/1.0/certificates/{fp}", body)
    else: q("POST", "/1.0/certificates", {**body, "certificate": "".join(pem.split("\n")[1:-2])})
for c in trusted.values(): incus("config", "trust", "remove", c["fingerprint"])
for name in have - set(P) - {"default"}: print(f"note: project {name} is no longer in the settings; its containers were left alone")
print("ok projects:", ", ".join(P) or "none", "| machines:", ", ".join(M) or "none")
PY
export PROJECTS MACHINES
python3 /dev/fd/3 </dev/null
exit
