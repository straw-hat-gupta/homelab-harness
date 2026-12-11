"""The request desk and its client, end to end, in a temporary folder. No network, no homelab."""
import json, os, pathlib, shutil, subprocess, sys, tempfile, unittest
T = pathlib.Path(__file__).resolve().parents[1] / "desk"

class Desk(unittest.TestCase):
    def setUp(self):
        self.d = pathlib.Path(tempfile.mkdtemp()); self.addCleanup(shutil.rmtree, self.d)
        (self.d / "root").mkdir(); (self.d / "bin").mkdir(); self.desk = self.d / "bin/desk.test"; shutil.copy(T / "desk", self.desk)
        (self.d / "root/desk.json").write_text(json.dumps({"machines": {"box-1": {"projects": ["demo", "other"]}, "box-2": {"projects": ["demo"]}},
                                                          "projects": {"demo": {"may": ["ask", "deploy"]}, "other": {"may": ["ask"]}}}))
        self.repo = self.d / "demo"; self.repo.mkdir()
        for c in (["init", "-q", "-b", "main"], ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "x"]): subprocess.run(["git", *c], cwd=self.repo, check=True)
        self.up("box-1")
        (self.d / "bin/hc").write_text(f"#!/bin/sh\n[ $1 = ls ] && echo '{{\"terminals\":[{{\"id\":\"t1\",\"labels\":{{\"herdr.space\":\"none\",\"herdr.tab\":\"lead\"}}}}]}}' || echo \"$@\" >>{self.d}/notes\n"); (self.d / "bin/hc").chmod(0o755)
        os.environ.pop("SQUAD_SPACE", None)
    def env(self): return {**os.environ, "DESK_ROOT": str(self.d / "root"), "HOMELAB_BOX": str(self.d / "box"), "HOMELAB_SSH": json.dumps(self.ssh), "PATH": f"{self.d}/bin:{os.environ['PATH']}"}
    def up(self, m): self.ssh = [sys.executable, str(self.desk), "serve", m]
    def off(self): self.ssh = ["false"]
    def hl(self, *a): p = subprocess.run([sys.executable, str(T / "homelab"), *a], cwd=self.repo, env=self.env(), capture_output=True, text=True); return p.stdout + p.stderr
    def sq(self, *a, data=""): p = subprocess.run([sys.executable, str(self.desk), *a], env=self.env(), input=data.encode(), capture_output=True); return (p.stdout + p.stderr).decode(errors="replace")
    def dep(self, *x): return self.hl("deploy", "--what", "install it", "--check", "curl it", "--expect", "200", *x)

    def test_question_and_answer(self):
        i = self.hl("ask", "how much memory is free?")[:21]
        self.assertIn(i, self.sq("list")); self.assertIn("never an approval", self.sq("show", i))
        self.sq("take", i); self.sq("answer", i, "--status", "done", data="27 GB \x1b[31mfree\x1b[0m password=hunter2hunter2")
        self.hl("sync"); self.hl("sync")
        notes = (self.d / "notes").read_text(); self.assertEqual(notes.count(i), 2); self.assertEqual(len(notes.splitlines()), 1)   # one note, once
        out = self.hl("result", i); self.assertIn("27 GB", out); self.assertNotIn("\x1b", out); self.assertNotIn("hunter2", out)
    def test_code_travels_with_the_request(self):
        i = self.dep()[:21]; b = self.d / "b"
        b.write_bytes(subprocess.run([sys.executable, str(self.desk), "bundle", i], env=self.env(), capture_output=True).stdout)
        head = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.repo, capture_output=True, text=True).stdout.strip()
        self.assertIn(head, subprocess.run(["git", "bundle", "list-heads", str(b)], capture_output=True, text=True).stdout)
    def test_refused(self):
        self.assertIn("may not ask for 'deploy'", self.dep("--project", "other"))
        self.assertIn("not registered", self.hl("ask", "x", "--project", "nothere"))
        self.assertIn("never send those", self.hl("ask", "use github_pat_" + "a" * 30))
        self.assertIn("what result is expected", self.hl("deploy", "--what", "x"))
        self.up("box-2"); self.assertIn("not registered", self.hl("ask", "x", "--project", "other"))
        self.assertEqual("no requests\n", self.sq("list"))
    def test_machine_off_then_on_sends_once(self):
        self.off(); o = self.hl("ask", "hello"); self.assertIn("sent by itself", o); i = o[:21]
        self.up("box-1"); self.hl("sync"); self.hl("sync"); self.assertEqual(self.sq("list").count(i), 1)
    def test_same_request_twice_is_one(self):
        r = {"id": "20260101-" + "a" * 12, "project": "demo", "space": "s", "action": "ask", "what": "x"}
        def put(m, r): return json.loads(subprocess.run([sys.executable, str(self.desk), "serve", m], env=self.env(), input=json.dumps({"do": "submit", "request": r}).encode() + b"\n", capture_output=True).stdout)
        self.assertTrue(put("box-1", r)["ok"]); self.assertTrue(put("box-1", r)["ok"])
        self.assertFalse(put("box-1", {**r, "what": "y"})["ok"]); self.assertFalse(put("box-2", r)["ok"])
        for bad in ({"id": "../../x"}, {"action": "rm"}, {"extra": "1"}, {"what": 5}, {"id": None}): self.assertFalse(put("box-1", {**r, "id": "20260101-" + "b" * 12, **bad})["ok"], bad)
        self.assertEqual(len(self.sq("list").splitlines()), 1)
    def test_other_machine_sees_nothing(self):
        i = self.hl("ask", "x")[:21]; self.up("box-2"); self.assertIn("no answer yet", self.hl("result", i)); self.assertIn("no request", self.hl("cancel", i)); self.assertIn("queued", self.sq("list"))
    def test_limit_turns_and_cancel(self):
        ids = [self.hl("ask", str(n))[:21] for n in range(5)]; self.assertIn("5 open requests", self.hl("ask", "6"))
        o = self.hl("ask", "x", "--project", "other")[:21]; self.assertIn(o, "\n".join(self.sq("list").splitlines()[:2]))
        self.assertIn("cancelled", self.hl("cancel", ids[0])); self.sq("take", ids[1]); self.assertIn("already working", self.hl("cancel", ids[1]))
    def test_garbage_does_not_crash(self):
        for g in (b"", b"[]\n", b"x\n", b'{"do":"submit","request":[]}\n', b'{"do":"get","ids":["../x",5]}\n', b'{"do":"submit","request":{},"bundle":99999999999}\n'):
            p = subprocess.run([sys.executable, str(self.desk), "serve", "box-1"], env=self.env(), input=g, capture_output=True); self.assertEqual((p.returncode, p.stderr), (0, b""), g); json.loads(p.stdout)
if __name__ == "__main__": unittest.main()
