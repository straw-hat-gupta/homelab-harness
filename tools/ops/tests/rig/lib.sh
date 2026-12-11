o() { docker exec -i ops runuser -u dev -- sudo -u opsbroker /usr/local/bin/ops-apply "$@"; }   # as the agent on the ops VM
ctl() { curl -sk "https://127.0.0.1:18006/ctl/$1" ${2:+-d "$2"}; }
approve() {  # what ops-approve does, for request $1
  docker exec ops bash -c "install -d -o root -g opsbroker -m 0750 /var/lib/ops-approvals; umask 027; python3 -c 'import json;print(json.load(open(\"/var/lib/opsbroker/pending/$1.json\"))[\"hash\"])' >/var/lib/ops-approvals/$1; chown root:opsbroker /var/lib/ops-approvals/$1"; }
wipe() { docker exec ops bash -c 'rm -rf /var/lib/opsbroker/pending/* /var/lib/opsbroker/vms /var/lib/ops-approvals/*'; ctl reset >/dev/null; }
