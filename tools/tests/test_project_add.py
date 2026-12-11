"""project-add's changes to the settings, and the whole command with stand-ins for the tools that reach machines."""
import importlib.machinery, importlib.util, json, os, pathlib, shutil, subprocess, sys, tempfile, unittest
T = pathlib.Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
l = importlib.machinery.SourceFileLoader("project_add", str(T / "project-add")); spec = importlib.util.spec_from_loader("project_add", l)
pa = importlib.util.module_from_spec(spec); l.exec_module(pa)
KEY = "ssh-ed25519 " + "A" * 68

class ProjectAdd(unittest.TestCase):
    def setUp(self):
        self.s = json.loads((T / "settings.example.json").read_text()); self.s["machines"]["vm-workbox-01"].pop("desk_key")
        self.d = pathlib.Path(tempfile.mkdtemp()); self.addCleanup(shutil.rmtree, self.d)
        (self.d / "lab").mkdir(); (self.d / "desk").mkdir(); shutil.copy(T / "project-add", self.d)
        for n, out in (("lab/lab-build", "ok projects"), ("lab/lab-connect", "ok"), ("desk/install", "installed"), ("desk/client-install", "installed. key:\n" + KEY)):
            f = self.d / n; f.write_text(f'#!/bin/sh\necho "{n} $*" >>"{self.d}/calls"\n[ ! -e "{self.d}/fail" ] || exit 1\necho "{out}"\n'); f.chmod(0o755)
        self.f = self.d / "s.json"; self.f.write_text(json.dumps(self.s))
    def run_it(self, *a):
        p = subprocess.run([sys.executable, str(self.d / "project-add"), *a], env={**os.environ, "HOMELAB_SETTINGS": str(self.f)}, capture_output=True, text=True)
        c = self.d / "calls"; calls = c.read_text().split("\n")[:-1] if c.exists() else []; c.unlink(missing_ok=True)
        return p, calls, json.loads(self.f.read_text())

    def test_new_project_may_only_ask(self):
        s = pa.add(self.s, "shop", "vm-workbox-01")
        self.assertEqual(s["projects"]["shop"]["may"], ["ask"]); self.assertEqual(s["machines"]["vm-workbox-01"]["projects"], ["demo", "shop"])
        self.assertNotIn("shop", self.s["projects"])
    def test_again_keeps_what_it_may(self):
        s = pa.add(pa.add(self.s, "shop", "vm-workbox-01", ["deploy", "ask"]), "shop", "vm-workbox-01")
        self.assertEqual(s["projects"]["shop"]["may"], ["ask", "deploy"])
    def test_refused(self):
        for n, m, may in (("Shop", "vm-workbox-01", None), ("../x", "vm-workbox-01", None), ("shop", "nope", None), ("shop", "vm-workbox-01", ["root"]), ("shop", "vm-workbox-01", [])):
            with self.assertRaises(ValueError): pa.add(self.s, n, m, may)
    def test_first_project_connects_the_machine_once(self):
        p, calls, s = self.run_it("shop", "--on", "vm-workbox-01", "--may", "ask,deploy")
        self.assertEqual(p.returncode, 0, p.stderr); self.assertEqual([c.split(" ")[0] for c in calls], ["lab/lab-build", "desk/install", "desk/client-install", "desk/install"])
        self.assertEqual(s["machines"]["vm-workbox-01"]["desk_key"], KEY); self.assertEqual(self.f.stat().st_mode & 0o777, 0o600); self.assertIn("squad up --space shop", p.stdout)
        p, calls, s = self.run_it("shop", "--on", "vm-workbox-01"); self.assertEqual(len(calls), 2)
    def test_remove(self):
        self.run_it("shop", "--on", "vm-workbox-01"); (self.d / "fail").touch()
        p, _, s = self.run_it("shop", "--on", "vm-workbox-01", "--remove"); self.assertEqual(p.returncode, 1); self.assertIn("shop", s["projects"])
        (self.d / "fail").unlink(); p, _, s = self.run_it("shop", "--on", "vm-workbox-01", "--remove")
        self.assertEqual(p.returncode, 0); self.assertNotIn("shop", s["projects"]); self.assertIn("demo", s["projects"])
        self.assertEqual(self.run_it("demo", "--on", "vm-workbox-01", "--remove")[0].returncode, 1)
if __name__ == "__main__": unittest.main()
