#!/bin/bash
# Test rig: container `ops` = the ops VM, installed with the real installer; container `p15` = the new VM; fake Proxmox on the Mac.
# Nothing here reaches the real Proxmox, Tailscale or GitHub accounts. Usage: up.sh SQUAD_WORKTREE
set -euo pipefail
cd "$(dirname "$0")/../.."; W=${RIG_TMP:?}; SQ=$(cd "$1" && pwd); mkdir -p "$W"
docker build -q -t p15-systemd tests/rig >/dev/null
[ -f "$W/c.pem" ] || openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=fake -keyout "$W/k.pem" -out "$W/c.pem" \
  -addext "subjectAltName=IP:192.0.2.11,DNS:api.tailscale.com" -addext "basicConstraints=critical,CA:TRUE" 2>/dev/null
pkill -f fake_proxmox.py 2>/dev/null || true; sleep 0.5
BOX=p15 nohup python3 tests/rig/fake_proxmox.py 18006 "$W/c.pem" "$W/k.pem" >"$W/fake.log" 2>&1 &
docker rm -f ops p15 >/dev/null 2>&1 || true
docker network rm p15net >/dev/null 2>&1 || true; docker network create --subnet 100.100.0.0/24 p15net >/dev/null  # stands in for Tailscale
docker run -d --name p15 --network p15net --hostname vm-test-01 --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock p15-systemd /sbin/init >/dev/null
docker run -d --name ops --network p15net --network-alias vm-ops-01.example.ts.net --hostname vm-ops-01 --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock p15-systemd /sbin/init >/dev/null
# the "VM" gets a stand-in tailscale
docker cp -q tests/rig/tailscale p15:/usr/local/bin/tailscale; docker cp -q tests/rig/tailscale ops:/usr/local/bin/tailscale
# squad repo with one signed release, served from a folder through git's own URL rewrite
rm -rf "$W/rel"; git clone -q --bare "$SQ" "$W/rel"; git -C "$W/rel" tag -l 'rel/*' | xargs git -C "$W/rel" tag -d >/dev/null
[ -f "$W/sign" ] || ssh-keygen -q -t ed25519 -N '' -f "$W/sign"; [ -f "$W/other" ] || ssh-keygen -q -t ed25519 -N '' -f "$W/other"
B=$(git -C "$SQ" rev-parse main)
tag() { git -C "$W/rel" -c user.name=t -c user.email=t@t -c gpg.format=ssh -c "user.signingkey=$W/$2" tag -s -m "$1" "$1" "$B"; }
tag rel/2026.12.10 sign
for c in p15 ops; do docker cp -q "$W/rel" $c:/srv/rel; docker exec $c bash -c 'chown -R dev:dev /srv/rel; git config --system safe.directory /srv/rel; git config --system url./srv/rel.insteadOf https://github.com/example/squad.git'; done
# the ops VM: what exists before the installer runs (the tokens), then the real installer
docker exec ops bash -c 'for i in $(seq 30); do systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && break; sleep 1; done; apt-get install -y -qq socat iproute2 openssl openssh-server jq >/dev/null 2>&1; useradd -r -m -d /var/lib/opsbroker -s /usr/sbin/nologin opsbroker
 install -d -o root -g opsbroker -m 750 /etc/ops
 echo "PVEAPIToken=ops@pve!write=dummy" >/etc/ops/write.token; echo "PVEAPIToken=ops@pve!read=dummy" >/etc/ops/read.token
 echo "{\"id\":\"x\",\"secret\":\"OAUTHSECRET\"}" >/etc/ops/tailscale-oauth.json; echo github_pat_DUMMYSECRET >/etc/ops/squad-release.token
 echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGZha2VrZXlmYWtla2V5ZmFrZWtleWZha2VrZXlmYWtl dev mac" >/etc/ops/vm-ssh-keys.pub
 chown opsbroker /etc/ops/*; chmod 400 /etc/ops/*
 install -d -o dev -g dev -m 700 /home/dev/.config /home/dev/.config/proxmox; install -o dev -g dev -m 600 /etc/ops/read.token /home/dev/.config/proxmox/read.token
 rm /etc/sudoers.d/dev; loginctl enable-linger dev
 for a in 11 12; do ip addr add 192.0.2.$a/32 dev lo; done  # all node addresses stay inside this container
 grep -v tailscale /etc/hosts >/tmp/h; echo "127.0.0.1 api.tailscale.com" >>/etc/hosts
 for x in 192.0.2.11:8006 127.0.0.1:443; do setsid socat TCP-LISTEN:${x#*:},bind=${x%:*},fork,reuseaddr TCP:host.docker.internal:18006 >/dev/null 2>&1 & done'
docker cp -q "$W/c.pem" ops:/usr/local/share/ca-certificates/fake.crt; docker exec ops update-ca-certificates >/dev/null 2>&1
echo "dev namespaces=\"git\" $(cut -d' ' -f1-2 "$W/sign.pub")" | docker exec -i ops bash -c 'cat >/etc/ops/allowed_signers; chown opsbroker /etc/ops/allowed_signers; chmod 400 /etc/ops/allowed_signers'
export HOMELAB_SETTINGS=$PWD/tests/rig/settings.json PATH="$PWD/tests/rig/mac:$PATH"; ./install >/dev/null
echo "rig is up"
