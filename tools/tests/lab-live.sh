#!/bin/bash
# Live check of the shared lab. Run on a connected machine:  lab-live.sh PROJECT    (uses and removes its own containers)
set -u; export PATH=$HOME/.local/bin:$PATH; P=${1:?which project}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; F=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; F=1; fi; }
r() { lab run --project "$P" "$@" 2>"$T/err"; }
n() { incus --project "$P" list lab: -f csv 2>/dev/null | grep -c . ; }
mkdir "$T/repo"; cd "$T/repo" && git init -q && mkdir out && echo hello >f && echo r >out/r && git add . && git -c user.name=t -c user.email=t@example.com commit -qm x; echo no >uncommitted
B=$(n)
ok "the commit arrives, uncommitted files do not" "$(r -- 'echo $(cat f) $(ls | tr "\n" " ") $LAB_COMMIT')" "hello f out $(git rev-parse HEAD)"
r --no-code -- 'exit 7'; ok "exit code comes back" $? 7
r --no-code --timeout 0 -- 'sleep 30'; ok "time limit" $? 124
r --get out -- true; ok "results come back" "$(cat lab-out/out/r)" r
ok "Docker works" "$(r --no-code --docker --memory 2 -- 'docker run --rm hello-world 2>/dev/null | grep -c "Hello from"')" 1
r --no-code --memory 64 -- true; ok "project memory limit" "$? $(grep -c 'limits.memory' "$T/err")" "1 1"
lab run --project nothere --no-code -- true 2>"$T/err"; ok "another project is refused" "$? $(grep -c 'does not have permission' "$T/err")" "1 1"
lab run --project "$P" --no-code -- 'sleep 100' 2>/dev/null & sleep 15; kill $!; wait $!; ok "stopping it removes the container" "$(n)" "$B"
for a in 10.0.0.1 192.168.1.1 100.100.100.100; do ok "no way to $a" "$(r --no-code -- "timeout 4 bash -c '</dev/tcp/$a/443' 2>/dev/null && echo open || echo blocked")" blocked; done
[ -z "${LAN:-}" ] || ok "no way to the home network ($LAN)" "$(r --no-code -- "timeout 4 bash -c '</dev/tcp/${LAN%:*}/${LAN#*:}' 2>/dev/null && echo open || echo blocked")" blocked
incus project create lab:nope >/dev/null 2>&1; ok "cannot make projects" $? 1
incus project set lab:"$P" limits.containers=100 >/dev/null 2>&1; ok "cannot change its limits" $? 1
incus --project "$P" launch images:ubuntu/24.04 lab:priv -c security.privileged=true -q >/dev/null 2>&1 </dev/null; ok "no full-rights container" $? 1
(r --no-code -- 'sleep 5' & lab run --project "$P" --no-code -- 'sleep 5' 2>/dev/null & wait); ok "two at once, nothing left" "$(n)" "$B"
exit $F
