"""ops-apply's approvals and the settings converter, without Docker or a network. The full checks are in tools/ops/tests."""
import contextlib, hashlib, importlib.machinery, importlib.util, io, json, os, pathlib, shutil, subprocess, sys, tempfile, unittest
T = pathlib.Path(__file__).resolve().parents[1] / "ops"
RIG = T / "tests/rig/settings.json"

def conf(what, settings=None, *more):
    env = {**os.environ, "HOMELAB_SETTINGS": str(settings or RIG)}
    return subprocess.run([sys.executable, str(T / "config.py"), what, *more], env=env, capture_output=True, text=True)

class Approvals(unittest.TestCase):
    def setUp(self):
        sys.dont_write_bytecode = True
        l = importlib.machinery.SourceFileLoader("ops_apply", str(T / "ops-apply")); spec = importlib.util.spec_from_loader("ops_apply", l)
        self.o = o = importlib.util.module_from_spec(spec); l.exec_module(o); sys.modules["ops_apply"] = o
        self.d = pathlib.Path(tempfile.mkdtemp()); self.addCleanup(shutil.rmtree, self.d)
        o.CONF.update(json.loads(conf("ops").stdout)); o.PENDING_DIR, o.APPROVAL_DIR, o.NEWVM, o.log = str(self.d / "p"), str(self.d / "a"), "/nope", lambda *a, **k: None
        (self.d / "a").mkdir(); self.calls = []; self.vm = {"vmid": 200, "type": "qemu", "name": "svc", "node": "pve-2", "status": "running"}; self.cfg = {"memory": 2048}
        def api(m, path, params=None, token_file=None):
            if m != "GET": self.calls.append((m, path, params)); return None
            if path == "/pools/managed": return {"members": [self.vm]}
            return dict(self.cfg) if path.endswith("/config") else []
        o.api = api; stat = os.stat
        class Root:   # approvals are made by root; here they are ours
            def __init__(s, st): s.st_uid, s.st_mtime = 0, st.st_mtime
        o.os = type("os", (), {**{k: getattr(os, k) for k in dir(os) if not k.startswith("__")}, "stat": staticmethod(lambda p: Root(stat(p)))})
    def ask(self, *a):
        with contextlib.redirect_stdout(io.StringIO()) as out: self.o.request(a[0], list(a[1:]))
        return out.getvalue().split("request ")[1][:12], out.getvalue()
    def approve(self, i):
        r = json.loads((self.d / "p" / f"{i}.json").read_text())
        (self.d / "a" / i).write_text(hashlib.sha256(json.dumps({k: r[k] for k in ("id", "action", "args", "will")}, sort_keys=True).encode()).hexdigest())
    def refused(self, text, i):
        with self.assertRaisesRegex(self.o.OpsError, text): self.o.a_run([i])
        self.assertEqual(self.calls, [])
    def test_every_change_waits(self):
        for a in (["stop", "200"], ["shutdown", "200"], ["reboot", "200"], ["set", "200", "memory=4096"], ["grow-disk", "200", "+5"], ["create", "300", "x"], ["clone", "200", "300", "x"], ["destroy", "200"]):
            i, _ = self.ask(*a); self.refused("not approved", i)
        self.assertFalse({"stop", "set", "create", "clone", "destroy", "rollback", "lab-reset"} & set(self.o.ACTIONS))
    def test_shows_and_does_the_same(self):
        i, out = self.ask("set", "200", "memory=4096"); self.assertIn("memory: 2048 -> 4096", out); self.approve(i)
        self.assertEqual(self.o.a_run([i])[0], "OK"); self.assertEqual(self.calls, [("PUT", "/nodes/pve-2/qemu/200/config", {"memory": "4096"})])
        self.calls.clear(); self.refused("already used", i)
    def test_bound_to_what_was_shown(self):
        i, _ = self.ask("set", "200", "memory=4096"); self.approve(i); self.cfg["memory"] = 8192; self.refused("something changed", i)
        i, _ = self.ask("stop", "200"); self.approve(i); self.vm["name"] = "other"; self.refused("something changed", i)
        i, _ = self.ask("stop", "200"); self.approve(i); f = self.d / "p" / f"{i}.json"; f.write_text(f.read_text().replace('"stop"', '"destroy"', 1)); self.refused("does not match", i)
    def test_refused_values(self):
        for a in (["set", "200", "name=x\n"], ["set", "200", "cpu=host"], ["stop", "401"], ["stop", "105"], ["clone", "200", "401", "x"], ["create", "110", "x"], ["stop", "200\n"], ["stop", "201"], ["rollback", "200", "nope"]):
            with self.assertRaises(self.o.OpsError, msg=str(a)): self.ask(*a)

class Settings(unittest.TestCase):
    def use(self, change):
        s = json.loads(RIG.read_text()); change(s); f = tempfile.NamedTemporaryFile("w", suffix=".json"); json.dump(s, f); f.flush(); self.addCleanup(f.close); return f.name
    def test_desk_list_holds_only_rights(self):
        self.assertEqual(json.loads(conf("desk").stdout), {"machines": {"vm-workbox-01": {"projects": ["demo"]}}, "projects": {"demo": {"may": ["ask", "deploy"]}, "other": {"may": ["ask"]}}})
    def test_key_lines_are_locked(self):
        k = "ssh-ed25519 " + "A" * 68; f = self.use(lambda s: s["machines"]["vm-workbox-01"].update(desk_key=k + " some comment"))
        self.assertEqual(conf("keys", f, "/x/desk serve").stdout, f'restrict,command="/x/desk serve vm-workbox-01" {k} vm-workbox-01\n')
        for bad in ("ssh-rsa AAAA", k + "\nssh-ed25519 " + "B" * 68 + "x", "-----BEGIN PRIVATE KEY", 'command="sh" ' + k):
            p = conf("keys", self.use(lambda s: s["machines"]["vm-workbox-01"].update(desk_key=bad)), "x"); self.assertTrue(p.returncode or p.stdout.count("\n") == 1, bad)
        two = self.use(lambda s: (s["machines"]["vm-workbox-01"].update(desk_key=k), s["machines"].update({"vm-b": {"desk_key": k}}))); self.assertIn("same desk_key", conf("keys", two, "x").stderr)
    def test_mistakes_are_named(self):
        for change, text in ((lambda s: s.pop("ops"), "ops.api_hosts is missing"), (lambda s: s["ops"]["protected"].append(110), "protected list"),
                             (lambda s: s["projects"]["demo"].update(may=["root"]), "unknown"), (lambda s: s["machines"].update({"a b": {}}), "bad name"), (lambda s: s["machines"]["vm-workbox-01"]["projects"].append("zz"), "not in the settings")):
            f = self.use(change); self.assertIn(text, conf("ops", f).stderr + conf("desk", f).stderr)
if __name__ == "__main__": unittest.main()
