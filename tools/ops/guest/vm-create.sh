# vm-create: base software, Tailscale and Herdr. STEP=base installs; STEP=join adds the one-time Tailscale key.
tailscale_state() { tailscale status --json 2>/dev/null | jget BackendState || true; }

report() {
  [ "$(tailscale_state)" = Running ] || return 0
  echo tailscale=up
  echo "hostname=$(tailscale status --json | jget Self.DNSName | cut -d. -f1)"
  tailscale status --json | python3 -c 'import json,sys; sys.exit("tag:workbox" not in (json.load(sys.stdin)["Self"].get("Tags") or []))' \
    || die "this VM is in Tailscale without tag:workbox"
  as_sam hc ls --json >/dev/null 2>&1 || die "Herdr does not answer"
  ok "Tailscale: $VM_NAME, tag:workbox"
  ok "Herdr: $(as_sam hc --version)"
}

base() {
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
  if command -v cloud-init >/dev/null; then cloud-init status --wait >>"$LOG" 2>&1 || [ $? = 2 ] || die "first-boot setup failed (cloud-init status)"; fi
  id "$U" >/dev/null 2>&1 || die "user $U does not exist; is the template right?"
  [ "$(hostname)" = "$VM_NAME" ] || quiet hostnamectl set-hostname "$VM_NAME"
  local apt="apt-get -o DPkg::Lock::Timeout=600 -y -q" need="" p
  install -d -m 0755 /etc/apt/keyrings
  . /etc/os-release
  if [ ! -s /etc/apt/sources.list.d/tailscale.list ]; then
    quiet curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/$VERSION_CODENAME.noarmor.gpg" -o /usr/share/keyrings/tailscale-archive-keyring.gpg
    quiet curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/$VERSION_CODENAME.tailscale-keyring.list" -o /etc/apt/sources.list.d/tailscale.list
  fi
  if [ ! -s /etc/apt/sources.list.d/github-cli.list ]; then
    quiet curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" >/etc/apt/sources.list.d/github-cli.list
  fi
  for p in openssh-server tailscale gh git jq ripgrep curl ca-certificates xz-utils build-essential python3-jsonschema python3-venv \
           bubblewrap apparmor-utils apparmor-profiles libatomic1 unattended-upgrades; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "ok installed" || need="$need $p"
  done
  if [ -n "$need" ]; then quiet $apt update; quiet $apt install --no-install-recommends $need; fi
  ok "base software"

  # Keys only. No passwords, no root password login.
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\n' >/etc/ssh/sshd_config.d/10-ops.conf
  quiet systemctl try-reload-or-restart ssh
  # Codex's sandbox needs this Ubuntu profile
  local prof=/usr/share/apparmor/extra-profiles/bwrap-userns-restrict
  if aa-enabled -q 2>/dev/null && [ -f "$prof" ] && [ ! -f /etc/apparmor.d/bwrap-userns-restrict ]; then
    cp "$prof" /etc/apparmor.d/; quiet apparmor_parser -r /etc/apparmor.d/bwrap-userns-restrict
  fi

  quiet loginctl enable-linger "$U"
  for p in 1 2 3 4 5 6 7 8 9 10; do [ -S "/run/user/$(id -u "$U")/bus" ] && break; sleep 1; done
  if ! as_sam sh -c 'command -v hc' >/dev/null; then
    as_sam mkdir -p "$H/.cache/ops"
    quiet as_sam curl -fsSL https://releases.herdr.dev/core/install.sh -o "$H/.cache/ops/herdr.sh"
    quiet as_sam sh "$H/.cache/ops/herdr.sh"
  fi
  quiet systemctl enable --now tailscaled
  report
}

join() {
  [ "$(tailscale_state)" = Running ] && { report; return; }
  local f; f=$(mktemp -p /run); chmod 600 "$f"; trap "rm -f $f" EXIT
  printf '%s' "$TS_KEY" >"$f"
  timeout 120 tailscale up --auth-key="file:$f" --hostname="$VM_NAME" --advertise-tags="$TS_TAG" --ssh=false --accept-routes=false >>"$LOG" 2>&1 \
    || die "Tailscale did not accept this VM (details in the VM: $LOG)"
  report
}

main() { only_one; case $STEP in base) base;; join) join;; *) die "bad step";; esac; }
main </dev/null
exit
