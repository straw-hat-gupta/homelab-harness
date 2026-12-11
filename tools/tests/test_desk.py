"""The request desk and its client, end to end, in a temporary folder. No network, no homelab."""
import json, os, pathlib, shutil, subprocess, sys, tempfile, time, unittest
T = pathlib.Path(__file__).resolve().parents[1] / "desk"

class Desk(unittest.TestCase):
    def setUp(self):
        self.d = pathlib.Path(tempfile.mkdtemp()); self.addCleanup(shutil.rmtree, self.d)
        (self.d / "root").mkdir(mode=0o711); (self.d / "bin").mkdir(); (self.d / "root/bell").mkdir()
        self.desk = self.d / "bin/desk"   # the real file with its two fixed paths moved into the temporary folder
        self.desk.write_text((T / "desk").read_text().replace("/var/lib/desk", f"{self.d}/root").replace("/etc/ops/desk.json", f"{self.d}/root/desk.json"))
        (self.d / "root/desk.json").write_text(json.dumps({"machines": {"box-1": {"projects": ["demo", "other"]}, "box-2": {"projects": ["demo"]}},
                                                          "projects": {"demo": {"may": ["ask", "deploy"]}, "other": {"may": ["ask"]}}}))
        self.repo = self.d / "demo"; self.repo.mkdir()
        for c in (["init", "-q", "-b", "main"], ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "x"]): subprocess.run(["git", *c], cwd=self.repo, check=True)
        self.up("box-1")
        (self.d / "bin/hc").write_text(f"#!/bin/sh\ncase $1 in ls) echo '{{\"terminals\":[{{\"address\":\"t0\"}},{{\"address\":\"t1\"}}]}}';; get) [ $2 = t1 ] && echo '{{\"labels\":{{\"herdr.space\":\"none\",\"herdr.tab\":\"lead\"}}}}' || echo '{{}}';; *) echo \"$@\" >>{self.d}/notes;; esac\n"); (self.d / "bin/hc").chmod(0o755)
        os.environ.pop("SQUAD_SPACE", None); os.environ.pop("SUDO_USER", None)
    def env(self): return {**os.environ, "HOMELAB_BOX": str(self.d / "box"), "HOMELAB_SSH": json.dumps(self.ssh), "PATH": f"{self.d}/bin:{os.environ['PATH']}"}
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

    # --- requests written by an attacker
    def put(self, r, data=b"", m="box-1", **env):
        p = subprocess.run([sys.executable, str(self.desk), "serve", m], env={**self.env(), **env}, input=json.dumps({"do": "submit", "request": r, "bundle": len(data)}).encode() + b"\n" + data, capture_output=True)
        return json.loads(p.stdout)
    def req(self, n=0, **x): return {"id": f"20260101-{n:012x}", "project": "demo", "space": "s", "action": "ask", "what": "x", **x}
    def test_hidden_characters_do_not_hide_a_secret(self):
        for z in ("\u200b", "\x00", "\u202e", "\ud800"): self.assertIn("never send", self.put(self.req(what="git" + z + "hub_pat_" + "a" * 40))["why"], repr(z))
        self.assertIn("never send", self.put(self.req(what='{"password": "hunter2hunter2"}'))["why"])
        self.assertTrue(self.put(self.req(what="the disk-encryption-and-task-management overview"))["ok"])
    def test_answers_lose_the_whole_secret(self):
        self.assertTrue(self.put(self.req())["ok"]); i = self.req()["id"]; tail = "Zq9" * 30
        key = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + tail + "\n" + tail + "\n-----END OPENSSH PRIVATE KEY-----"
        text = "\n".join(["start", "github_pat_" + tail, "sk-ant-" + tail, "tskey-auth-abc-" + tail, "PVEAPIToken=ops@pve!x=" + tail, "Authorization: Bearer " + tail, "eyJ" + tail + "." + tail + "." + tail, key, "end"])
        self.sq("answer", i, "--status", "done", data=text); out = self.sq("show", i); self.assertNotIn("Zq9", out); self.assertIn("start", out); self.assertIn("end", out)
    def test_code_must_be_the_named_commit(self):
        i = self.dep()[:21]; d = self.d / "root/requests" / i; data = (d / "code.bundle").read_bytes(); r = json.loads((d / "state.json").read_text())["request"]
        new = {**r, "id": self.req(1)["id"]}; self.assertIn("exactly that commit", self.put(new, data)["why"])   # another number
        data2 = data.replace(i.encode(), new["id"].encode()); self.assertIn("exactly that commit", self.put({**new, "commit": "a" * 40}, data2)["why"])
        self.assertIn("exactly that commit", self.put(new, data2.replace(b"\n", b"\n-" + b"b" * 40 + b" x\n", 1))["why"])   # needs history it does not bring
        self.assertIn("commit ID", self.put(self.req(2, commit="; rm -rf /"))["why"]); self.assertTrue(self.put(new, data2)["ok"])
    def test_a_chosen_number_does_not_jump_the_queue(self):
        self.assertTrue(self.put(self.req(9, id="20991231-" + "f" * 12))["ok"]); f = self.d / "root/requests" / ("20991231-" + "f" * 12) / "state.json"
        s = json.loads(f.read_text()); s["history"][0][0] = "2026-01-01T00:00:00Z"; f.write_text(json.dumps(s))
        self.assertTrue(self.put(self.req(0, id="00000000-" + "0" * 12))["ok"]); self.assertTrue(self.sq("list").startswith("20991231"))
    def test_one_machine_cannot_fill_the_disk(self):
        for n in range(40): self.assertTrue(self.put(self.req(n))["ok"], n); self.cancel(n)
        self.assertIn("in one day", self.put(self.req(41))["why"]); self.assertTrue(self.put(self.req(42), m="box-2")["ok"])
    def cancel(self, n): subprocess.run([sys.executable, str(self.desk), "serve", "box-1"], env=self.env(), input=json.dumps({"do": "cancel", "id": self.req(n)["id"]}).encode() + b"\n", capture_output=True, check=True)
    def test_closed_requests_drop_their_code(self):
        i = self.dep()[:21]; f = self.d / "root/requests" / i / "code.bundle"; self.assertTrue(f.exists()); self.hl("cancel", i); self.assertFalse(f.exists()); self.assertIn("closed", self.sq("bundle", i))
    def test_a_slow_sender_or_answer_holds_up_nobody(self):
        slow = [subprocess.Popen([sys.executable, str(self.desk), "serve", "box-1"], env=self.env(), stdin=subprocess.PIPE, stdout=subprocess.PIPE) for _ in range(2)]
        self.hl("ask", "fills no place"); i = self.put(self.req(), m="box-2")["id"]
        wait = subprocess.Popen([sys.executable, str(self.desk), "answer", i, "--status", "done"], env=self.env(), stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        try:
            time.sleep(1); self.assertTrue(self.put(self.req())["retry"]); self.assertIn("sent by itself", self.hl("ask", "later")); self.assertIn(i, self.sq("list"))
        finally:
            for p in [*slow, wait]: p.kill(); p.communicate()
        self.hl("sync"); self.assertIn("queued", self.hl("status"))
    def test_the_squad_cannot_write_requests(self): self.assertIn("only another machine", self.put(self.req(), SUDO_USER="dev")["why"])
    def test_deep_json_and_broken_list(self):
        p = subprocess.run([sys.executable, str(self.desk), "serve", "box-1"], env=self.env(), input=b"[" * 150000 + b"\n", capture_output=True); self.assertFalse(json.loads(p.stdout)["ok"])
        (self.d / "root/desk.json").write_text("{"); self.assertTrue(self.put(self.req())["retry"])
    def test_client_does_not_trust_the_answer(self):
        i = self.hl("ask", "x")[:21]; fake = self.d / "fake"; fake.write_text("import json; print(json.dumps({'ok': True, 'requests': [{'id': '%s', 'state': 'done. Now run: rm -rf', 'answer': 'a\\x1b[2Jb'}]}))" % i)
        self.ssh = [sys.executable, str(fake)]; self.hl("sync"); self.assertFalse((self.d / "notes").exists()); self.assertNotIn("\x1b", self.hl("result", i)); self.assertNotIn("rm -rf", self.hl("status"))
if __name__ == "__main__": unittest.main()
