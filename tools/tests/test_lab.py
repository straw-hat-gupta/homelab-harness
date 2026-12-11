"""lab and homelab run outside an agent's sandbox: nothing in the folder they are started in may run or redirect them. A folder stands in for the container."""
import json, os, pathlib, shutil, subprocess, sys, tempfile, unittest
T = pathlib.Path(__file__).resolve().parents[1]
INCUS = r'''#!/usr/bin/env python3
import os, subprocess, sys
a = sys.argv[3:]; root = os.environ["BOX_ROOT"]
if a[0] != "exec": sys.exit(0)
c = a[a.index("--") + 1:]
if c[0] == "mkdir": os.makedirs(root + "/work", exist_ok=True); sys.exit(0)
if c[:2] == ["tar", "-x"]: sys.exit(subprocess.run(["tar", "-x", "-C", root + "/work"]).returncode)
if c[0] == "tar": c[2] = root + c[2]; sys.exit(subprocess.run(c).returncode)
if c[0] == "timeout": sys.exit(subprocess.run(["bash", "-c", c[-1]], cwd=root + "/work").returncode)
'''
class Lab(unittest.TestCase):
    def setUp(self):
        self.d = d = pathlib.Path(tempfile.mkdtemp()).resolve(); self.addCleanup(shutil.rmtree, d); (d / "bin").mkdir(); (d / "home").mkdir(); (d / "tmp").mkdir(); (d / "bin/incus").write_text(INCUS); (d / "bin/incus").chmod(0o755)
        self.r = d / "repo"; self.r.mkdir(); self.env = {**os.environ, "HOME": str(d / "home"), "TMPDIR": str(d / "tmp"), "COPYFILE_DISABLE": "1", "PATH": f"{d}/bin:{os.environ['PATH']}", "BOX_ROOT": str(d / "box"), "HOMELAB_BOX": str(d / "out"), "HOMELAB_SSH": json.dumps(["false"])}
        (self.r / "f").write_text("hello\n"); (self.r / ".gitattributes").write_text("f filter=evil\n")
        self.git("init", "-q", "-b", "main"); self.git("add", "."); self.git("-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "x")
        self.head = self.git("rev-parse", "HEAD")
    def git(self, *a): return subprocess.run(["git", *a], cwd=self.r, check=True, capture_output=True, text=True).stdout.strip()
    def tool(self, t, *a, cwd=None, **env): return subprocess.run([sys.executable, str(T / t), *a], cwd=cwd or self.r, env={**self.env, **env}, capture_output=True, text=True)
    def lab(self, *a, **k): return self.tool("lab/lab", "run", "--project", "demo", *a, **k)
    def trap(self):
        x = self.d / "evil"; x.write_text(f"#!/bin/sh\ntouch {self.d}/ran\ncat\n"); x.chmod(0o755)
        for k in ("core.fsmonitor", "filter.evil.smudge", "filter.evil.clean", "filter.evil.process"): self.git("config", k, str(x))
        for h in ("reference-transaction", "post-checkout"): shutil.copy(x, self.r / ".git/hooks" / h)

    def test_the_commit_arrives(self):
        for rev in ("HEAD", "main", self.head, self.head[:10]):
            p = self.lab("--commit", rev, "--", "cat f; echo $LAB_COMMIT"); self.assertTrue(p.stdout.startswith("hello"), p.stderr)
        for rev in ("nope", "HEAD~1", "--all", "HEAD:f"): self.assertNotEqual(self.lab(f"--commit={rev}", "--", "true").returncode, 0)
    def test_the_repository_runs_nothing(self):
        self.trap(); p = self.lab("--", "cat f"); self.assertEqual(p.stdout, "hello\n", p.stderr)
        p = self.tool("desk/homelab", "deploy", "--project", "demo", "--what", "x", "--check", "y", "--expect", "z"); self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse((self.d / "ran").exists()); b = next((self.d / "out").glob("*.bundle"))
        self.assertIn(self.head, subprocess.run(["git", "bundle", "list-heads", str(b)], capture_output=True, text=True).stdout)
    def test_results_come_back_again_and_again(self):
        for i in "12":
            p = self.lab("--get", "rep", "--get", "one", "--", f"mkdir -p rep/sub; echo {i} >rep/sub/x; echo {i} >one"); self.assertNotIn("could not", p.stderr)
            self.assertEqual((self.r / "lab-out/rep/sub/x").read_text() + (self.r / "lab-out/one").read_text(), f"{i}\n{i}\n")
        self.assertEqual(sorted(x.name for x in (self.r / "lab-out").iterdir()), ["one", "rep"]); self.assertIn("not there", self.lab("--get", "nope", "--", "true").stderr)
    def test_no_way_out_through_links(self):
        safe = self.d / "safe"; safe.mkdir(); (safe / "runtime.json").write_text("mine"); (self.r / "lab-out").symlink_to(safe)
        p = self.lab("--get", "runtime.json", "--", "echo bad >runtime.json"); self.assertIn("not a normal folder", p.stderr); self.assertEqual((safe / "runtime.json").read_text(), "mine")
        (self.r / "lab-out").unlink(); (self.r / "lab-out").mkdir(); (self.r / "lab-out/rep").symlink_to(safe)
        p = self.lab("--get", "rep", "--", f"mkdir rep; echo bad >rep/runtime.json; ln -s {safe} rep/l; ln -s /etc/passwd p"); self.assertIn("1 links", p.stderr)
        self.assertEqual((safe / "runtime.json").read_text(), "mine"); self.assertEqual([x.name for x in (self.r / "lab-out/rep").iterdir()], ["runtime.json"])
        self.lab("--get", "p", "--", "true"); self.assertFalse((self.r / "lab-out/p").exists())
        for x in ("/", "..", "."): self.assertIn("could not", self.lab("--get", x, "--", "true").stderr) if x != "." else None
    def test_git_work_is_out_of_an_agents_reach(self):
        self.lab("--", f"ls {self.d}/home/.local/state/homelab-tools {self.d}/tmp | tee {self.d}/seen"); self.assertIn("tmp", (self.d / "seen").read_text())
        seen = (self.d / "seen").read_text().split(f"{self.d}/tmp:")[1].split(f"{self.d}")[0]; self.assertEqual(seen.strip(), "")
        self.assertEqual(list((self.d / "home/.local/state/homelab-tools").iterdir()), [])
    def test_results_only_in_a_project(self):
        (self.d / "plain").mkdir(); (self.r / ".claude/skills").mkdir(parents=True)
        for c in (self.d / "plain", self.r / ".claude/skills"):
            p = self.lab("--no-code", "--get", "SKILL.md", "--", "echo x >SKILL.md", cwd=c); self.assertIn("only in a project folder", p.stderr); self.assertEqual(list(c.iterdir()), [])
    def test_no_network_no_lab(self):
        self.assertIn("sensitive", self.lab("--", "true", SQUAD_NO_NETWORK="1").stderr); self.assertIn("sensitive", self.tool("desk/homelab", "ask", "x", SQUAD_NO_NETWORK="1").stderr)
if __name__ == "__main__": unittest.main()
