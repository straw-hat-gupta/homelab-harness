"""Fake Proxmox API + Tailscale API for tests. Guest-agent calls run for real in a Docker container that stands in for the VM.
Keeps Proxmox behaviours the tools depend on: errors by HTTP status, new firewall rules go on top, nextid says 400 if taken."""
import http.server, json, os, ssl, subprocess, sys, threading, urllib.parse
S = {"vms": {}, "fw": {}, "pids": {}, "calls": [], "fail": {}, "nodes_mem": 32 * 2**30, "extra": [], "ts_keys": 0}
BOX = os.environ.get("BOX", "p15")
LOCK = threading.Lock()

def vm(i, **k):
    S["vms"][i] = {"vmid": i, "type": "qemu", "node": "pve-2", "status": "stopped", "name": f"vm{i}", "template": 0, "pool": "managed", "snaps": {}, "config": {}, **k}

def reset():
    S.update(vms={}, fw={}, pids={}, calls=[], fail={}, nodes_mem=32 * 2**30, extra=[{"type": "qemu", "vmid": 105, "node": "pve-2", "maxmem": 8 * 2**30, "status": "running"}], ts_keys=0)
    vm(9000, name="agent-template", template=1, config={"scsi0": "local-zfs:base-9000-disk-0,size=3584M", "net0": "virtio=BC:24:11:00:00:01,bridge=vmbr0,firewall=1"})

class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def out(self, data, code=200, raw=False):
        b = json.dumps(data if raw else {"data": data}).encode()
        self.send_response(code, "err" if code >= 400 else None); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def go(self):
        u = urllib.parse.urlparse(self.path); body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        if u.path == "/ctl/reset": reset(); return self.out("ok")
        if u.path == "/ctl/state": return self.out({k: v for k, v in S.items() if k != "pids"})
        if u.path == "/ctl/set": S.update(json.loads(body)); return self.out("ok")
        if u.path == "/ctl/vm": d = json.loads(body); i = d.pop("vmid"); vm(i, **d); return self.out("ok")
        if u.path == "/api/v2/oauth/token": return self.out({"access_token": "tok"}, raw=True)
        if u.path == "/api/v2/tailnet/-/keys":
            S["ts_keys"] += 1; S["ts_req"] = json.loads(body); return self.out({"key": "tskey-auth-FAKE"}, raw=True)
        p = {k: (v if k == "command" else v[-1]) for k, v in urllib.parse.parse_qs(body or u.query, keep_blank_values=True).items()}
        path, m = u.path.replace("/api2/json", ""), self.command
        S["calls"].append([m, path, sorted(p)])
        for pat, code in S["fail"].items():
            if pat in f"{m} {path}": return self.out(None, code)
        with LOCK: r = self.route(m, path, p)
        if r == "404": return self.out(None, 501)
        if isinstance(r, tuple): return self.out(None, r[0])
        self.out(r)
    do_GET = do_POST = do_PUT = do_DELETE = go
    def route(self, m, path, p):
        q = path.strip("/").split("/")
        if q[0] == "pools": return {"members": [{k: v for k, v in x.items() if k not in ("config", "pool", "snaps")} for x in S["vms"].values() if x["pool"] == q[1]]}
        if path == "/cluster/nextid": return (400,) if int(p["vmid"]) in S["vms"] else p["vmid"]
        if path == "/cluster/resources":
            if "read" not in self.headers["Authorization"]: return []
            return [{"type": "node", "node": "pve-2", "maxmem": S["nodes_mem"]}, *S["extra"], *[{**x, "maxmem": int(x["config"].get("memory", 2048)) * 2**20} for x in S["vms"].values()]]
        if q[2:3] == ["tasks"]: return {"status": "stopped", "exitstatus": "OK"}
        if len(q) == 3: vm(int(p["vmid"]), name=p["name"], node=q[1]); return "UPID:create"
        i = int(q[3]); rest = "/".join(q[4:]); v = S["vms"].get(i)
        if not v: return (500,)
        if rest == "clone":
            n = int(p["newid"])
            if n in S["vms"]: return (500,)
            vm(n, name=p["name"], config={**v["config"], "description": p.get("description", "")}); return "UPID:clone"
        if rest == "config" and m == "GET": return v["config"]
        if rest == "config": v["config"].update(p); return None
        if rest == "resize": v["config"]["scsi0"] = f"local-zfs:vm-{i}-disk-0,size={p['size']}"; return "UPID:resize"
        if rest == "status/start": v["status"] = "running"; return "UPID:start"
        if rest in ("status/stop", "status/shutdown"): v["status"] = "stopped"; return "UPID:stop"
        if rest == "status/reboot": return "UPID:reboot"
        if rest == "snapshot" and m == "POST": v["snaps"][p["snapname"]] = {"name": p["snapname"], "snaptime": 1767225600}; return "UPID:snap"
        if rest == "snapshot": return [*v["snaps"].values(), {"name": "current"}]
        if q[4:5] == ["snapshot"] and q[5] not in v["snaps"]: return (500,)
        if rest.endswith("/rollback"): v["status"] = "stopped"; return "UPID:rollback"
        if q[4:5] == ["snapshot"] and m == "DELETE": del v["snaps"][q[5]]; return "UPID:delsnap"
        if rest == "status/current": return v
        if rest == "" and m == "DELETE": del S["vms"][i]; S["fw"].pop(i, None); return "UPID:del"
        if rest.startswith("firewall"): return self.fw(i, m, q[5:], p)
        if rest == "agent/ping": return {} if v["status"] == "running" else (500,)
        if rest == "agent/exec":
            if len(p["input-data"]) > 65536: return (400,)
            pr = subprocess.Popen(["docker", "exec", "-i", BOX, *p["command"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            S["pids"][pr.pid] = [pr, None]
            threading.Thread(target=lambda: S["pids"][pr.pid].__setitem__(1, pr.communicate(p["input-data"])), daemon=True).start()
            return {"pid": pr.pid}
        if rest == "agent/exec-status":
            pr, o = S["pids"][int(p["pid"])]
            return {"exited": 0} if o is None else {"exited": 1, "exitcode": pr.returncode, "out-data": o[0], "err-data": o[1]}
        return "404"
    def fw(self, i, m, q, p):
        f = S["fw"].setdefault(i, {"options": {}, "rules": [], "ipset": {}})
        if q[0] == "options":
            if m == "PUT": f["options"].update({k: (v if k.startswith("policy") else int(v)) for k, v in p.items()}); return None
            return f["options"]
        if q[0] == "ipset":
            if len(q) == 1:
                if m == "POST": f["ipset"][p["name"]] = []; return None
                return [{"name": n} for n in f["ipset"]]
            if m == "POST": f["ipset"][q[1]].append({"cidr": p["cidr"]}); return None
            return f["ipset"][q[1]]
        if m == "POST": f["rules"].insert(0, {**p, "enable": int(p.get("enable", 0))}); return None
        if m == "DELETE": del f["rules"][int(q[1])]; return None
        return [{**r, "pos": n} for n, r in enumerate(f["rules"])]

reset()
s = http.server.ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1])), H)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(sys.argv[2], sys.argv[3]); s.socket = c.wrap_socket(s.socket, server_side=True)
s.serve_forever()
