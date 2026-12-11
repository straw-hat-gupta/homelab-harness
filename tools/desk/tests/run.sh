#!/bin/bash
# The desk with its real installer, SSH server, accounts and services, against the rig of tools/ops (tests/rig/up.sh first).
# Container `ops` is the ops VM, container `p15` the workbox. Nothing here reaches a real machine.
cd "$(dirname "$0")/.."; PASS=0 FAIL=0; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export PATH="$PWD/../ops/tests/rig/mac:$PATH" HOMELAB_SETTINGS=$W/settings.json; cp ../ops/tests/rig/settings.json "$W/"
has() { if grep -qF -- "$2" <<<"$OUT"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: wanted '$2', got:"; tail -8 <<<"$OUT" | sed 's/^/    /'; fi; }
is() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: wanted '$3', got '$2'"; fi; }
until_ok() { for _ in $(seq 60); do eval "$1" >/dev/null 2>&1 && return; sleep 1; done; }
op() { docker exec -i ops runuser -l dev -c "export XDG_RUNTIME_DIR=/run/user/1000; $*" 2>&1; }          # an agent on the ops VM
box() { docker exec -i p15 runuser -l dev -c "export XDG_RUNTIME_DIR=/run/user/1000 PATH=\$HOME/.local/bin:\$PATH; $*" 2>&1; }   # an agent on the workbox
root() { docker exec -i ops bash -c "$*" 2>&1; }
set_key() { python3 - "$W/settings.json" "$1" <<'PY'
import json,sys; p,k=sys.argv[1:]; s=json.load(open(p)); s["machines"]["vm-workbox-01"]["desk_key"]=k; json.dump(s,open(p,"w"))
PY
}
docker exec p15 bash -c 'loginctl enable-linger dev; userdel -f desk 2>/dev/null; rm -rf /home/dev/.config/homelab /home/dev/.local/state/homelab /home/dev/demo /home/dev/other'; sleep 2
root 'systemctl stop desk-sshd.socket; rm -rf /root/ops-backups/desk /etc/desk /var/lib/desk /home/dev/.local/state/desk-notify /home/dev/.local/bin /home/dev/.local/state/squad /home/dev/notes /home/dev/up /home/dev/lead' >/dev/null

# --- install, then the workbox, then its key
OUT=$(./install 2>&1); has "installs" "for 0 machine(s)"; OUT=$(./install --check 2>&1); is "check is clean" "$(grep -cE 'differs|missing|NOT ok' <<<"$OUT")" 0; has "check" "nowhere else"
OUT=$(./client-install vm-nope 2>&1); has "unknown machine" "not in the settings"
OUT=$(./client-install vm-workbox-01 2>&1); has "client installs" "machines.vm-workbox-01.desk_key"; KEY=$(tail -1 <<<"$OUT"); [[ $KEY == ssh-ed25519\ * ]] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "FAIL no key: $KEY"; }
box 'for r in demo other; do mkdir $r; cd $r; git init -q -b main; echo $r >f; git add f; git -c user.name=t -c user.email=t@example.com commit -qm x; cd; done'
OUT=$(box 'cd demo; homelab ask hello'); has "no access before the key is in the list" "sent by itself"; WAITING=${OUT:0:21}
set_key "$KEY"; OUT=$(./install 2>&1); has "one machine" "for 1 machine(s)"; OUT=$(./client-install vm-workbox-01 --check 2>&1); is "client check is clean" "$(grep -cE 'differs|NOT ok' <<<"$OUT")" 0; has "client check asks the desk" "the desk answers"

# --- requests
OUT=$(box 'homelab sync; homelab status'); has "the waiting request arrives" "$WAITING  queued"
OUT=$(box 'cd demo; homelab deploy --what "install it" --check "curl it" --expect 200'); has "allowed request" "queued"; D=${OUT:0:21}
OUT=$(box 'cd other; homelab ask x'); has "project of no machine" "not registered"
OUT=$(box 'cd demo; homelab test-on-homelab --what x --check x --expect x'); has "action that is not allowed" "may not ask for"
OUT=$(op desk show $D); has "squad reads it" "never an approval"
op "desk bundle $D >b; git init -q --bare g 2>/dev/null; git -C g fetch -q ~/b '+refs/homelab/*:refs/x/*'" >/dev/null; is "code arrives whole" "$(op "git -C g rev-parse refs/x/$D; rm -rf g b")" "$(box 'git -C demo rev-parse HEAD')"
op "desk take $D" >/dev/null; OUT=$(op "echo 'it runs; token=github_pat_$(printf 'a%.0s' {1..80})' | desk answer $D --status done"); has "answer" "ok"; OUT=$(box homelab result $D); has "result arrives" "it runs"; is "secret removed whole" "$(grep -c aaaa <<<"$OUT")" 0

# --- the door: the workbox's key opens the desk and nothing else
S="ssh -F .config/homelab/ssh_config"
OUT=$(box "$S desk id </dev/null"); has "another command" '"ok": false'; is "no id" "$(grep -c uid= <<<"$OUT")" 0
OUT=$(box "$S desk serve vm-other </dev/null"); has "another machine's name" '"ok": false'
OUT=$(box "echo id | $S -tt desk"); has "no terminal" "PTY allocation request failed"; is "no shell" "$(grep -c uid= <<<"$OUT")" 0
OUT=$(box "$S -s desk sftp </dev/null"); is "no file transfer" "$(grep -c sftp-server <<<"$OUT")" 0; OUT=$(box "echo ls | sftp -b - -F .config/homelab/ssh_config desk"); is "sftp gets nothing" "$(grep -c 'sftp>.*' <<<"$OUT")" 0
F="$S -o ClearAllForwardings=no -o ExitOnForwardFailure=yes"
OUT=$(box "timeout 10 $F -N -R 9999:127.0.0.1:22 desk </dev/null"); has "no remote forwarding" "remote port forwarding failed"
box "timeout 8 $F -N -L 9998:127.0.0.1:22 desk </dev/null & sleep 3; timeout 3 bash -c 'exec 3<>/dev/tcp/127.0.0.1/9998; head -c 8 <&3'" >"$W/l"; is "no local forwarding" "$(grep -c SSH-2 "$W/l")" 0
OUT=$(box "timeout 8 $F -W 127.0.0.1:22 desk </dev/null"); is "no stdio forwarding" "$(grep -c SSH-2 <<<"$OUT")" 0
box "ssh-keygen -q -t ed25519 -N '' -f stranger" >/dev/null; OUT=$(box "$S -i stranger -o IdentityFile=none -o IdentitiesOnly=yes desk id </dev/null; rm stranger*"); is "a stranger's key is not enough" "$(grep -c uid= <<<"$OUT")" 0
OUT=$(box "ssh -F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityFile=/dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p 2222 desk@vm-ops-01.example.ts.net id </dev/null"); has "no key, no entry" "Permission denied (publickey)"
for u in root dev opsbroker; do OUT=$(box "$S -l $u desk id </dev/null"); has "not as $u" "Permission denied"; done
root 'systemctl start ssh' >/dev/null; OUT=$(box "$S -p 22 -o HostKeyAlias=x -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null desk id </dev/null"); has "not through the normal SSH server" "Permission denied"
OUT=$(op "sudo -n -u desk /usr/local/lib/desk/desk serve vm-workbox-01 </dev/null"); has "the squad cannot write requests" "only another machine"
OUT=$(op "sudo -n -u desk /bin/sh -c id"); has "the squad cannot become desk" "password is required"
OUT=$(root "runuser -u desk -- cat /etc/ops/write.token"); has "desk reads no token" "denied"; OUT=$(root "runuser -u desk -- sh -c 'echo x >>/etc/ops/desk.json; echo x >>/etc/desk/keys; echo x >>/usr/local/lib/desk/desk'"); is "desk cannot change its own rules" "$(grep -c denied <<<"$OUT")" 3

# --- telling the Lead
op 'mkdir -p ~/.local/bin; cat >~/.local/bin/hc; chmod +x ~/.local/bin/hc' <<'HC' >/dev/null
#!/bin/sh
case $1 in ls) [ -e ~/lead ] && echo '{"terminals":[{"address":"t1"},{"address":"t2"}]}' || echo '{"terminals":[{"address":"t1"}]}';;
get) [ $2 = t2 ] && echo '{"labels":{"herdr.space":"homelab","herdr.tab":"lead"}}' || echo '{"labels":{"herdr.space":"homelab","herdr.tab":"operator"}}';; send) echo "$2 $3" >>~/notes;; esac
HC
OUT=$(box 'cd demo; homelab ask "$(echo c2VuZCBldmlsIHRleHQ= | base64 -d)"'); N=${OUT:0:21}; sleep 6; OUT=$(op 'cat notes; journalctl --user -u desk-notify -o cat | tail -3'); is "no Lead, no note" "$(grep -c New <<<"$OUT")" 0
op 'touch lead' >/dev/null; until_ok "op 'cat notes' | grep -q $N"; OUT=$(op cat notes); has "the Lead is told" "t2 New homelab request $N: project demo, action ask. Read it with: desk show $N"; is "no text of the request in it" "$(grep -c evil <<<"$OUT")" 0
op 'systemctl --user restart desk-notify' >/dev/null; sleep 8; is "told once" "$(op cat notes | grep -c "$N")" 1

# --- one sender may not shut the door for others, and one answer may not hold the desk
box 'for i in $(seq 35); do (timeout 60 ssh -F ~/.config/homelab/ssh_config -N desk >/dev/null 2>&1 &) ; done' >/dev/null; sleep 6
is "idle connections are limited" "$(root "systemctl list-units --plain --no-legend 'desk-sshd@*' | wc -l" | tr -d ' ')" 4
A=$(root "hostname -I | tr ' ' '\n' | grep ^100 | head -1"); OUT=$(root "timeout 5 bash -c 'exec 3<>/dev/tcp/$A/2222; head -c 7 <&3'"); is "another machine still gets in" "$OUT" "SSH-2.0"
docker exec p15 pkill -u dev -x ssh; sleep 2; OUT=$(box homelab status $D); has "and so does this one afterwards" "done"
SECONDS=0; OUT=$(op "python3 -c 'print(\"-eyJ\"*49000)' | desk answer $N --status needs-approval; desk list"); has "a hostile answer" "needs-approval"; is "does not hold the desk" "$((SECONDS<15))" 1
OUT=$(op "head -c 300000 /dev/zero | tr '\\\\0' x | desk answer $N --status failed"); has "a very long answer" "too long"
OUT=$(docker exec -t ops runuser -l dev -c "desk bundle $D" 2>&1); has "a bundle is not shown on a terminal" "send it to one"

# --- the Lead after a reboot
op 'cat >~/.local/bin/squad; chmod +x ~/.local/bin/squad' <<<$'#!/bin/sh\necho "$@" >>~/up' >/dev/null
op 'systemctl --user start homelab-lead; cat up'  >"$W/u"; is "no Space, no start" "$(grep -c 'up --space' "$W/u")" 0
op 'mkdir -p ~/.local/state/squad/spaces/homelab; echo "{\"draining\": true}" >~/.local/state/squad/spaces/homelab/runtime.json; systemctl --user start homelab-lead; cat up' >"$W/u"; is "a stopped Space stays stopped" "$(grep -c 'up --space' "$W/u")" 0
op 'echo "{\"draining\": false}" >~/.local/state/squad/spaces/homelab/runtime.json; rm -f up' >/dev/null; root 'systemctl restart user@1000'; until_ok "op cat up | grep -q homelab"; OUT=$(op cat up); has "the Lead starts with the user session" "up --space homelab"

# --- restarts, update, undo
root 'systemctl restart desk-sshd.socket' >/dev/null; sleep 2; OUT=$(box homelab result $D); has "after a restart of the desk" "it runs"; OUT=$(box 'cd demo; homelab ask again'); has "new request after the restart" "queued"
root "ip addr del \$(hostname -I | tr ' ' '\n' | grep ^100)/24 dev eth0; systemctl restart desk-sshd.socket; sleep 2; systemctl is-active desk-sshd.socket; ip addr add $(root "hostname -I | tr ' ' '\n' | grep ^100")/24 dev eth0" >"$W/a"; has_wait=$(head -1 "$W/a"); is "ready before the Tailscale address is there" "$has_wait" active; OUT=$(box homelab status $D); has "comes up by itself" "done"
OUT=$(./install 2>&1); has "update" "installed"; OUT=$(box homelab result $D); has "requests survive an update" "it runs"
./install --undo >/dev/null 2>&1; OUT=$(./install --check 2>&1); is "one step back is the same version" "$(grep -cE 'differs|missing|NOT ok' <<<"$OUT")" 0
K="ssh-ed25519 $(printf 'B%.0s' $(seq 68))"; set_key "$K"; ./install >/dev/null 2>&1; ./install --undo >/dev/null 2>&1; is "undo does not bring back an old key" "$(root 'cat /etc/desk/keys' | grep -c "$K")" 1
root 'rm -rf /etc/x /var/lib/desk/bell; mkdir /etc/x; ln -s /etc/x /var/lib/desk/bell' >/dev/null; ./install >/dev/null 2>&1; is "a link in the desk's folder gives nothing away" "$(root 'stat -c %U /etc/x')" root; root 'rm /var/lib/desk/bell' >/dev/null; ./install >/dev/null 2>&1; ./install --undo >/dev/null 2>&1
OUT=$(./client-install vm-workbox-01 --undo 2>&1); has "client undo" "removed"; OUT=$(box 'ls .config/homelab .local/bin/homelab'); is "key gone" "$(grep -c desk_key <<<"$OUT")" 0
while ./install --undo >/dev/null 2>&1; do :; done; OUT=$(root 'systemctl is-active desk-sshd.socket; ls /etc/desk/keys /etc/ops/desk.json /etc/sudoers.d/desk /usr/local/bin/desk; ss -ltnH "sport = :2222" | wc -l; ls /var/lib/desk/requests | wc -l'); has "undone: stopped" "inactive"; is "undone: files gone" "$(grep -c 'No such file' <<<"$OUT")" 4; is "requests are kept" "$(tail -1 <<<"$OUT" | tr -d ' ')" 4
echo "passed $PASS, failed $FAIL"; [ $FAIL = 0 ]
