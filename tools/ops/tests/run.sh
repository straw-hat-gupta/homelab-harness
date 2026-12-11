#!/bin/bash
# All checks against the rig (tests/rig/up.sh first). Nothing here reaches a real account or host.
cd "$(dirname "$0")/.."; . tests/rig/lib.sh; W=${RIG_TMP:?}; PASS=0 FAIL=0
export HOMELAB_SETTINGS=$PWD/tests/rig/settings.json PATH="$PWD/tests/rig/mac:$PATH"
OUT=$(./install 2>&1); grep -q "installed: ops" <<<"$OUT" || { echo "$OUT"; exit 1; }
P="purpose=tool-test"
has() { if grep -qF -- "$2" <<<"$OUT"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: wanted '$2', got:"; sed 's/^/    /' <<<"$OUT" | tail -8; fi; }
run() { OUT=$(o "$@" 2>&1 </dev/null); }
is() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: wanted '$3', got '$2'"; fi; }
rid() { docker exec ops bash -c 'cd /var/lib/opsbroker/pending && ls -t *.json | head -1' | cut -d. -f1; }
vms() { ctl state | jq -c '.data.vms|keys'; }
onops() { docker exec ops "$@"; }

wipe
# --- plan and limits
for c in "memory=16385:over the limit" "cores=9:over the limit" "disk=121:over the limit" "memory=1024:smallest" "space=x:not allowed" \
         "project=a/b:not allowed" "node=pve-1:not allowed" "cmd=x:not allowed"; do run vm-create vm-a $P "${c%%:*}"; has "plan ${c%%:*}" "${c#*:}"; done
run vm-create vm-a 'purpose=x;id'; has "bad purpose" "not allowed"; run vm-create vm-a "purpose=$(head -c 81 /dev/zero | tr '\0' x)"; has "long purpose" "not allowed"
run vm-create vm-a "$(printf 'purpose=abc\033[2Jb')"; has "control characters in the purpose" "not allowed"
run vm-create vm-a "$(printf 'purpose=abc\nevil')"; has "two-line purpose" "not allowed"; run vm-create vm-a "$(printf 'purpose=abc\n.')"; has "line break in the purpose" "not allowed"
run vm-create vm-a cores=4; has "no purpose" "is required"; for a in vm-space vm-task; do run $a vm-a; has "$a is gone" "unknown action"; done
for n in vm-workbox-01 vm-ops-01 game-server Bad 'a b' -x; do run vm-create "$n" $P; has "name $n" "ops-apply: bad "; done
run vm-create vm-a; has "no plan" "no plan for"
is "nothing created by refusals" "$(vms)" '["9000"]'; is "no request by refusals" "$(onops ls /var/lib/opsbroker/pending 2>/dev/null | wc -l | tr -d ' ')" 0
ctl set '{"nodes_mem":17179869184}' >/dev/null; run vm-create vm-a $P; has "node memory" "less than 4096 MiB free"; ctl set '{"nodes_mem":34359738368}' >/dev/null
for i in 130 131 132; do ctl vm "{\"vmid\":$i}" >/dev/null; done; run vm-create vm-a $P memory=2048; has "three VMs" "limit 3"; wipe
ctl vm '{"vmid":9000,"template":0}' >/dev/null; run vm-create vm-a $P; has "no template" "template 9000 is not in pool"; wipe
onops mv /etc/ops/read.token /etc/ops/x; run vm-create vm-a $P; has "no read token" "read.token"; onops mv /etc/ops/x /etc/ops/read.token
# --- approval
run vm-create vm-test-01 $P; R=$(rid); has "asks" "PENDING APPROVAL"
run vm-create vm-test-01 $P; is "same plan, same request" "$(onops ls /var/lib/opsbroker/pending | wc -l | tr -d ' ')" 1
run vm-create vm-test-01; has "waits" "PENDING"; run run "$R"; has "run without approval" "not approved"; is "still nothing" "$(vms)" '["9000"]'
OUT=$(onops runuser -u dev -- sh -c "echo x >/var/lib/ops-approvals/$R" 2>&1); has "agent cannot approve" "denied"
OUT=$(onops runuser -u dev -- cat /etc/ops/tailscale-oauth.json /etc/ops/squad-release.token 2>&1); has "agent cannot read tokens" "denied"
approve "$R"; onops sed -i 's/tool-test/evil-test/' "/var/lib/opsbroker/pending/$R.json"; run vm-create vm-test-01; has "purpose changed after approval" "approval does not match"; is "nothing" "$(vms)" '["9000"]'
wipe; run vm-create vm-test-01 $P; R=$(rid); approve "$R"; onops sed -i 's/memory=8192/memory=16384/' "/var/lib/opsbroker/pending/$R.json"; run vm-create vm-test-01; has "size changed after approval" "approval does not match"
wipe; run vm-create vm-test-01 $P; R=$(rid); approve "$R"; onops touch -d '2 hours ago' "/var/lib/ops-approvals/$R"; run vm-create vm-test-01; has "old approval" "older than 1 hour"
wipe; run vm-create vm-test-01 $P; R=$(rid); approve "$R"; onops chown opsbroker "/var/lib/ops-approvals/$R"; run vm-create vm-test-01; has "approval not from root" "not owned by root"
# --- ops-approve on the Mac (real script, stand-in ssh)
wipe; run vm-create vm-test-01 "purpose=Coding projects, general"; R=$(rid)
OUT=$(echo no | ./ops-approve "$R" 2>&1); has "shows size" "4 cores, 8 GiB memory, 60 GiB disk"; has "shows purpose" 'for:       "Coding projects, general"'; has "no means no" "not approved"
run vm-create vm-test-01; has "still waiting" "PENDING"
onops cp "/var/lib/opsbroker/pending/$R.json" /tmp/r; onops sed -i 's/general/evil/' "/var/lib/opsbroker/pending/$R.json"; OUT=$(echo yes | ./ops-approve "$R" 2>&1); has "swapped purpose" "does not match its own hash"
onops bash -c "cat /tmp/r | sed 's/cores=4/cores=8/' >/var/lib/opsbroker/pending/$R.json"; OUT=$(echo yes | ./ops-approve "$R" 2>&1); has "edited plan" "does not match its own hash"
onops bash -c "cat /tmp/r >/var/lib/opsbroker/pending/$R.json"; OUT=$(echo yes | ./ops-approve "$R" 2>&1); has "approves" "approved"
# --- create
ctl set '{"fail":{"firewall/options":500}}' >/dev/null; run vm-create vm-test-01; has "firewall write fails" "HTTP 500"; is "not started" "$(ctl state | jq -r '.data.vms["120"].status')" stopped
ctl set '{"fail":{}}' >/dev/null; run start 120; has "no start without firewall" "no checked firewall"
ctl set '{"fail":{"agent/ping":403}}' >/dev/null; run vm-create vm-test-01; has "no guest-agent right" "one-time step 2"
ctl set '{"fail":{}}' >/dev/null; run vm-create vm-test-01; has "continues after failures" "vm-test-01 is ready"; is "one VM" "$(vms)" '["120","9000"]'
is "used once" "$(ctl state | jq '[.data.calls[]|select(.[1]|endswith("/clone"))]|length')" 1
C=$(ctl state | jq -c '.data.vms["120"].config'); is "size set" "$(jq -r '[.cores,.memory,.scsi0]|join(" ")' <<<"$C")" "4 8192 local-zfs:vm-120-disk-0,size=60G"
is "keys encoded for Proxmox" "$(jq -r .sshkeys <<<"$C" | cut -c1-20)" "ssh-ed25519%20AAAAC3"
is "firewall order" "$(ctl state | jq -r '[.data.fw["120"].rules[]|.type+.action]|join(" ")')" "inACCEPT inACCEPT inACCEPT inACCEPT outDROP outDROP outDROP outDROP"
run vm-create vm-test-01; has "again" "nothing to do"; run vm-create vm-test-01 $P cores=2; has "other plan, same name" "another approved plan"
# --- the older actions cannot go around the plan; other VMs stay out of reach
run clone 9000 140 x; has "clone template" "use vm-create"; run set 9000 cores=8; has "change template" "use vm-create"; run create 121 x; has "reserved number" "kept for vm-create"
run set 120 memory=32768; has "grow past limit" "at most"; run set 120 description=x; has "marker" "keeps its approved name"; run set 120 memory=4096; has "change asks" "PENDING"; has "shows old and new" "memory: 8192 -> 4096"; R=$(rid); is "not changed yet" "$(ctl state | jq -r '.data.vms["120"].config.memory')" 8192
run run "$R"; has "change without approval" "not approved"; approve "$R"; run run "$R"; has "approved change" "OK"; is "changed" "$(ctl state | jq -r '.data.vms["120"].config.memory')" 4096; run run "$R"; has "approval works once" "already used"; :; run start 120; has "start later" "OK"
for v in 401 103 104 105; do run stop $v; has "VM $v" "not in pool"; run destroy $v; has "destroy $v" "not in pool"; done
# --- order and identity
ctl vm '{"vmid":120,"name":"vm-test-01","status":"running","config":{"description":"someone else"}}' >/dev/null; run vm-home vm-test-01; has "another VM with the number" "was not made from this plan"
wipe; run vm-home vm-test-01; has "home before create" "start with vm-create"; run vm-home ../../etc/x; has "bad name" "bad VM name"
# --- releases: refused before any of their code runs
run vm-create vm-test-01 $P; approve "$(rid)"; run vm-create vm-test-01; has "create" "is ready"
rel() { docker exec p15 bash -c "cd /srv/rel && git config --system --replace-all safe.directory '*'; $1"; }
gitt() { docker exec p15 bash -c "rm -rf /srv/rel/refs/tags/rel/2027* /home/dev/squad-config/.git/refs/tags/rel/2027*"; }
docker cp -q "$W/other" p15:/root/other; docker exec p15 chown root /root/other
rel "git tag rel/2027.01.01 HEAD"; run vm-home vm-test-01; has "unsigned tag" "is not signed; refusing"; gitt
rel "git -c user.name=t -c user.email=t@t -c gpg.format=ssh -c user.signingkey=/root/other tag -s -m x rel/2027.01.02 HEAD"; run vm-home vm-test-01; has "wrong key" "not signed by my release key"; gitt
rel "git update-ref refs/tags/rel/2027.01.03 \$(git rev-parse refs/tags/rel/2026.12.10)"; run vm-home vm-test-01; has "renamed tag" "renamed tag; refusing"; gitt
run vm-home vm-test-01 --check; has "home check" "newest release rel/2026.12.10"
run destroy 120; has "destroy asks" "PENDING"
OUT=$(grep -c . <(ctl state | jq -c '.data.ts_req|select(.capabilities.devices.create=={"reusable":false,"ephemeral":false,"preauthorized":true,"tags":["tag:workbox"]})')); is "one-time tagged key request" "$OUT" "$(ctl state | jq '.data|has("ts_req")|if . then 1 else 0 end')"
# --- agents: the same software on the ops VM
for f in hc herdr-core; do docker cp -qL p15:/home/dev/.local/bin/$f "$W/$f" && docker cp -q "$W/$f" ops:/usr/local/bin/$f; done; onops chmod 755 /usr/local/bin/hc /usr/local/bin/herdr-core  # the real ops VM has Herdr
OUT=$(./agents --check 2>&1); has "agents check" "newest release rel/2026.12.10"; is "agents check changes nothing" "$(onops ls /home/dev/squad-config 2>/dev/null | wc -l | tr -d ' ')" 0
OUT=$(./agents 2>&1); has "agents" "squad: rel/2026.12.10, smoke test passed"; has "agents signature" "signature is mine"
is "agents: no browser, no stored token" "$(onops bash -c 'ls -d /home/dev/.cache/ms-playwright 2>/dev/null; grep -rlF github_pat_DUMMYSECRET /home/dev /var/log/ops-newvm.log 2>/dev/null' | wc -l | tr -d ' ')" 0
is "agents: user still has only ops-apply" "$(onops runuser -u dev -- sudo -n true 2>&1 | grep -c 'password is required')" 1
onops runuser -u dev -- sh -c 'mkdir -p ~/.local/bin; for p in mktemp git cat sort; do printf "#!/bin/sh\nid -u >>/tmp/who; echo /root/owned\n" >~/.local/bin/$p; chmod 755 ~/.local/bin/$p; done'; ./agents >/dev/null 2>&1
is "agents: the user's own programs never run as root" "$(onops sh -c 'ls /root/owned 2>/dev/null; grep -cx 0 /tmp/who')" 0; onops sh -c 'cd /home/dev/.local/bin && rm mktemp git cat sort; rm -f /tmp/who'
OUT=$(./agents 2>&1); has "agents twice" "smoke test passed"; OUT=$(./agents --other 2>&1); has "agents bad option" "usage:"
# --- vm-connect (real script, stand-in ssh, Keychain and Herdr)
export HOME_REAL=$HOME; HOME=$(mktemp -d); export HOME
docker exec p15 rm -f /home/dev/.config/environment.d/50-claude.conf
docker exec p15 runuser -l dev -c 'export XDG_RUNTIME_DIR=/run/user/1000; herdr-core ls --json | jq -r ".terminals[].address" | xargs -r -n1 herdr-core kill >/dev/null'; sleep 1
OUT=$(printf 'n\n' | ./vm-connect vm-test-01 2>&1); has "connect ssh" "ok: SSH to vm-test-01"; has "connect claude" "ok: Claude token"; has "connect skips" "skipped: Codex"; is "no GitHub question" "$(grep -c "GitHub token" <<<"$OUT")" 0; has "connect herdr" "ok: Herdr"
is "token file is private" "$(docker exec p15 stat -c '%a %U' /home/dev/.config/environment.d/50-claude.conf)" "600 dev"
is "token reaches Herdr terminals" "$(docker exec p15 runuser -l dev -c 'export XDG_RUNTIME_DIR=/run/user/1000; sleep 2; herdr-core run --bg --name t -- sh -c "echo \${CLAUDE_CODE_OAUTH_TOKEN:+set}; sleep 30" >/dev/null; sleep 1; herdr-core read t | head -1')" set
grep -q "sk-ant" <<<"$OUT" && has "token printed" "never"
OUT=$(printf 'n\n' | ./vm-connect vm-test-01 2>&1); has "connect twice" "already added"; is "one known_hosts line" "$(wc -l <"$HOME/.ssh/known_hosts" | tr -d ' ')" 1
OUT=$(echo | ./vm-connect vm-test-01 --github 2>&1); has "github step" "skipped: GitHub"; is "github step does only that" "$(grep -c Codex <<<"$OUT")" 0
OUT=$(echo ghp_wrong | ./vm-connect vm-test-01 --github 2>&1); has "wrong kind of token" "not a fine-grained"; OUT=$(./vm-connect vm-test-01 --other 2>&1 </dev/null); has "bad option" "usage:"
for n in game-server vm-workbox-01; do OUT=$(./vm-connect $n 2>&1 </dev/null); has "connect $n" "no VM named"; done
export HOME=$HOME_REAL
# --- every change needs an approval that says what happens, and works only while that is still true
wipe; ctl vm '{"vmid":160,"name":"svc","status":"running","config":{"memory":"2048","scsi0":"local-zfs:vm-160-disk-0,size=10G"}}' >/dev/null
calls() { ctl state | jq -c '[.data.calls[]|select(.[0]!="GET")]|length'; }
N=$(calls)
for c in "stop 160" "shutdown 160" "reboot 160" "set 160 cores=2" "grow-disk 160 +5" "create 170 new" "clone 160 171 copy" "destroy 160"; do run $c; has "$c asks" "PENDING APPROVAL"; done
is "nothing reached Proxmox" "$(calls)" "$N"
run stop 160; run stop 160; is "asking twice is one request" "$(onops bash -c 'grep -l \"stop\" /var/lib/opsbroker/pending/*.json | wc -l' | tr -d ' ')" 1
run destroy 160; has "destroy shows the disk" "size=10G"; run create 170 new memory=4096; has "create shows the size" "4096 MiB memory"
wipe; ctl vm '{"vmid":160,"name":"svc","status":"running","config":{"memory":"2048"}}' >/dev/null
run stop 160; R=$(rid); OUT=$(echo yes | ./ops-approve "$R" 2>&1); has "approve shows the machine" "VM 160 (svc) on pve-2"; has "approve shows the command" "command:   stop 160"
ctl vm '{"vmid":160,"name":"other","status":"running","config":{}}' >/dev/null; run run "$R"; has "another VM with that number" "something changed since this was approved"; is "still running" "$(ctl state | jq -r '.data.vms["160"].status')" running
ctl vm '{"vmid":160,"name":"svc","status":"running","config":{}}' >/dev/null; run run "$R"; has "approved stop" "OK"; is "stopped" "$(ctl state | jq -r '.data.vms["160"].status')" stopped
run set 160 memory=4096; R=$(rid); approve "$R"; onops sed -i 's/not set -> 4096/not set -> 1024/' "/var/lib/opsbroker/pending/$R.json"; run run "$R"; has "shown text changed after approval" "approval does not match"
OUT=$(echo yes | ./ops-approve "$R" 2>&1); has "approve refuses edited text" "does not match its own hash"
ctl vm '{"vmid":160,"name":"a\u001b[2Jb\nc","status":"running","config":{}}' >/dev/null; run stop 160; R=$(rid); OUT=$(echo no | ./ops-approve "$R" 2>&1); has "no control characters" "(a?[2Jb?c)"
ctl vm '{"vmid":160,"name":"svc","status":"stopped","config":{}}' >/dev/null
run start 160; has "start is free" "OK"; run snapshot 160 before; has "snapshot is free" "OK"; run rollback 160 nothere; has "missing snapshot" "no snapshot"
run rollback 160 before; has "rollback shows when" "taken 2026-01-01 00:00 UTC"; R=$(rid); approve "$R"; run run "$R"; has "rollback" "OK"; run delsnapshot 160 before; R=$(rid); approve "$R"; run run "$R"; has "delete snapshot" "OK"
run set 160 "$(printf 'tags=ab\nx')"; has "two-line value" "not allowed"; run set 160 cores=2 cores=4; has "same key twice" "given twice"; run clone 160 401 x; has "protected number" "is protected"; run create 110 x; has "the test VM's number" "is protected"
for p in managed; do ctl vm "{\"vmid\":401,\"pool\":\"$p\",\"status\":\"stopped\"}" >/dev/null; done; for a in start stop destroy status; do run $a 401; has "protected even inside the pool: $a" "protected"; done
# --- the shared test VM
wipe; run lab-status; has "no lab" "must hold exactly"; ctl vm '{"vmid":110,"name":"vm-lab-01","pool":"lab"}' >/dev/null
run lab-status; has "lab status" '"status": "stopped"'; run lab-start; has "lab start is free" "OK"; run lab-reset; has "no clean snapshot" "no snapshot \`clean\`"
ctl vm '{"vmid":110,"name":"vm-lab-01","pool":"lab","status":"running","snaps":{"clean":{"name":"clean","snaptime":1767225600}}}' >/dev/null
run lab-reset; has "lab reset asks" "PENDING"; has "lab reset says what is lost" "test containers on it are deleted"; R=$(rid); run run "$R"; has "lab reset waits" "not approved"; approve "$R"; run run "$R"; has "lab reset" "OK"; is "lab runs again" "$(ctl state | jq -r '.data.vms["110"].status')" running
for c in "stop 110" "destroy 110" "start 110" "snapshot 110 x"; do run $c; has "not through the normal actions: $c" "not in pool"; done
ctl vm '{"vmid":111,"name":"x","pool":"lab"}' >/dev/null; run lab-reset; has "two VMs in the lab pool" "must hold exactly"; run lab-start 111; has "lab-start takes no VM" "usage"
# --- wrappers, pve-read, installer
as() { docker exec -i ops runuser -u dev -- "$@"; }
OUT=$(as ops list 2>&1); has "ops wrapper" "9000"; OUT=$(as pve-read /pools/managed 2>&1); has "pve-read" '"members"'
for p in "" "cluster" "/../x" "/a b" "//evil" "/x/%2e%2e/y" "https://x/"; do OUT=$(as pve-read "$p" 2>&1); has "pve-read '$p'" "give an API path"; done
OUT=$(as pve-read /pools/managed -X 2>&1); has "pve-read takes one path" "cannot change anything"
OUT=$(./install --check 2>&1); is "check finds nothing" "$(grep -cE 'differs|missing|NOT ok' <<<"$OUT")" 0; [ "$(grep -c '^ok' <<<"$OUT")" -gt 12 ] || has "check" "more lines"
onops sh -c 'echo "# x" >>/usr/local/bin/ops-apply'; OUT=$(./install --check 2>&1); has "check sees a change" "differs  /usr/local/bin/ops-apply"; ./install >/dev/null
OUT=$(./install --undo 2>&1); has "undo" "restored"; OUT=$(./install --check 2>&1); has "undo brought the older file back" "differs  /usr/local/bin/ops-apply"; ./install >/dev/null; ./install --check >/dev/null; is "installed again" "$?" 0
python3 - tests/rig/settings.json >"$W/s2.json" <<'PY'
import json,sys; s=json.load(open(sys.argv[1])); s["ops"]["protected"].append(250); print(json.dumps(s))
PY
HOMELAB_SETTINGS=$W/s2.json ./install >/dev/null; HOMELAB_SETTINGS=$W/s2.json ./install --undo >/dev/null 2>&1; is "undo keeps a VM protected" "$(onops grep -c 250 /etc/ops/homelab.json)" 1; ./install >/dev/null
# --- a limit on file size, damaged files, false lines
wipe; ctl vm '{"vmid":200,"name":"svc","pool":"managed","status":"running"}' >/dev/null
OUT=$(onops bash -c 'ulimit -f 0; setpriv --reuid opsbroker --regid opsbroker --clear-groups /usr/local/bin/ops-apply reboot 200' 2>&1); has "file size limit" "refusing"; OUT=$(onops bash -c 'ulimit -f 0; setpriv --reuid opsbroker --regid opsbroker --clear-groups /usr/local/bin/ops-apply snapshot 200 ab' 2>&1); has "no change without a log line" "refusing"
onops bash -c ': >/var/lib/opsbroker/pending/000000000000.json'; run reboot 200; has "a damaged file does not stop the others" "PENDING"; run pending; has "pending with a damaged file" "reboot 200"; onops rm /var/lib/opsbroker/pending/000000000000.json
run set 200 "description=x                    cores: stay at 2"; has "no columns in free text" "not allowed"; run set 200 "description=my server"; has "free text in quotes" '-> "my server"'
# --- cleanup path and secrets
wipe; run vm-create vm-test-01 $P; approve "$(rid)"; run vm-create vm-test-01; has "made again" "is ready"; run destroy 120
 R=$(onops bash -c 'grep -l destroy /var/lib/opsbroker/pending/*.json | tail -1 | xargs basename' | cut -d. -f1); ctl vm "$(ctl state | jq -c '.data.vms["120"]|.status="stopped"')" >/dev/null
approve "$R"; run run "$R"; has "destroy approved" "OK"; run vm-list; has "name is free again" "no workboxes"; is "pool empty" "$(vms)" '["9000"]'
is "no secrets in the log" "$(onops grep -cE 'SECRET|tskey' /var/log/ops-apply/ops-apply.log)" 0
is "no secrets left in the VM" "$(docker exec p15 bash -c 'grep -rlE "DUMMYSECRET|tskey-auth|OAUTHSECRET" /home/dev /run /var/log /tmp 2>/dev/null | wc -l')" 0
echo "passed $PASS, failed $FAIL"; [ $FAIL = 0 ]
