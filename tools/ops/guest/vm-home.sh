# vm-home: newest signed squad release, the agent folder from its template, Claude Code, Codex and the browser.
# The GitHub token is used for this download only and is not stored in the VM.
SRC=$H/squad-config CFG=$H/.config/squad
NODE_V=v26.14.0
NODE_SHA_x64=9d71dc178e15eb59247e7acfc863b1ad501d0c8feffbec81ff775d43cfb0e8f1
NODE_SHA_arm64=99064162db575e6a4cf77a6c34ea278b41d535808078766ec6ebd833915e872b
PLAYWRIGHT=0.1.25  # the pin in config/tool-recipes.json

# Root downloads and checks; the agents' user gets only the checked result, as a file it cannot change. That user never sees the token,
# and root never uses a name, a file or a program that the user chose: on the ops VM it has no other way to root.
REL=/var/lib/ops-release
rgit() { env -i HOME=/nonexistent PATH=/usr/bin:/bin LANG=C.UTF-8 GIT_TERMINAL_PROMPT=0 /usr/bin/git "$@"; }
with_token() {  # Git with the read-only token, through a file of root's that is deleted when this script ends
  if [ -z "${TOKF:-}" ]; then
    TOKF=$(mktemp -p /run ops-release.XXXXXX); trap 'rm -f "$TOKF"' EXIT
    printf 'username=x-access-token\npassword=%s\n' "$RELEASE_TOKEN" >"$TOKF"
  fi
  rgit -c credential.helper= -c credential.helper="!cat $TOKF; :" "$@"
}

newest_signed() {  # prints the tag; refuses anything not signed by my key, before any of its code runs
  local tag obj
  tag=$(rgit -C "$REL/git" tag -l 'rel/[0-9]*' | grep -E '^rel/[0-9]{4}\.[0-9]{2}\.[0-9]{2}(\.[0-9]+)?$' | sort -V | tail -1)
  [ -n "$tag" ] || die "no squad release exists yet (no rel/* tag on GitHub)"
  obj=$(rgit -C "$REL/git" rev-parse "refs/tags/$tag")
  [ "$(rgit -C "$REL/git" cat-file -t "$obj")" = tag ] || die "$tag is not signed; refusing it"
  [ "$(rgit -C "$REL/git" cat-file tag "$obj" | sed -n '/^$/q; s/^tag //p')" = "$tag" ] || die "$tag is a renamed tag; refusing it"
  rgit -c gpg.ssh.allowedSignersFile="$REL/allowed_signers" -c gpg.ssh.program=/usr/bin/ssh-keygen -C "$REL/git" verify-tag "$obj" 2>&1 \
    | grep -q '^Good "git" signature for ' || die "$tag is not signed by my release key; refusing it"
  echo "$tag"
}

home_folder() {  # copy the template; update files I have not changed, keep the ones I have
  local t=$1 last=$H/.local/state/agent-home f kept=""
  [ -d "$t" ] || die "this release has no templates/agent-home"
  while IFS= read -r -d '' f; do as_sam mkdir -p "$H/$f"; done < <(cd "$t" && find . -mindepth 1 -type d -print0)
  while IFS= read -r -d '' f; do
    [ "${f##*/}" = .gitkeep ] && continue
    cmp -s "$t/$f" "$H/$f" || { [ -e "$H/$f" ] && ! cmp -s "$last/$f" "$H/$f" && { kept="$kept ${f#./}"; continue; }
                                as_sam install -m 0644 "$t/$f" "$H/$f"; }
    as_sam install -D -m 0644 "$t/$f" "$last/$f"
  done < <(cd "$t" && find . -type f -print0)
  ok "agent folder: $H${kept:+ (kept your changed files:$kept)}"
}

installer() { # name, url, shell
  as_sam sh -c "command -v $1" >/dev/null && return
  as_sam mkdir -p "$H/.cache/ops"
  quiet as_sam curl -fsSL "$2" -o "$H/.cache/ops/$1.sh"
  quiet as_sam env CODEX_NON_INTERACTIVE=true "$3" "$H/.cache/ops/$1.sh"
  as_sam sh -c "command -v $1" >/dev/null || die "$1 was installed but is not on the path"
}

node_browser() {
  if [ "$(as_sam node --version 2>/dev/null || true)" != "$NODE_V" ]; then
    local a sha f; case $(uname -m) in x86_64) a=x64 sha=$NODE_SHA_x64;; aarch64) a=arm64 sha=$NODE_SHA_arm64;; *) die "no Node build for $(uname -m)";; esac
    f=$H/.cache/ops/node.tar.xz
    as_sam mkdir -p "$H/.cache/ops" "$H/.local/opt" "$H/.local/bin"
    quiet as_sam curl -fsSL "https://nodejs.org/dist/$NODE_V/node-$NODE_V-linux-$a.tar.xz" -o "$f"
    echo "$sha  $f" | sha256sum -c --quiet >>"$LOG" 2>&1 || die "the Node download has the wrong checksum"
    quiet as_sam tar -xJf "$f" -C "$H/.local/opt"
    as_sam ln -sfn "$H/.local/opt/node-$NODE_V-linux-$a" "$H/.local/opt/node"
    for f in node npm npx; do as_sam ln -sfn "$H/.local/opt/node/bin/$f" "$H/.local/bin/$f"; done
    quiet as_sam npm config set prefix "$H/.local"
  fi
  case "$(as_sam playwright-cli --version 2>/dev/null || true)" in *"$PLAYWRIGHT"*) ;; *) quiet as_sam npm install -g "@playwright/cli@$PLAYWRIGHT";; esac
  if ! ls -d "$H"/.cache/ms-playwright/chromium_headless_shell-* >/dev/null 2>&1; then
    quiet as_sam sh -c "cd $H/.cache/ops && playwright-cli install-browser chromium --only-shell --with-deps"
  fi
  printf %s "$AGENT_BROWSER" | base64 -d | as_sam sh -c "cat >$H/.local/bin/agent-browser.new && chmod 755 $H/.local/bin/agent-browser.new && mv $H/.local/bin/agent-browser.new $H/.local/bin/agent-browser"
  ok "browser: Playwright CLI $PLAYWRIGHT, headless Chromium"
}

now_on() { as_sam squad status --json 2>/dev/null | jget release 2>/dev/null || true; }

main() {
  only_one
  local tag
  if [ "$CHECK" = 1 ]; then
    with_token --version >/dev/null  # makes the token file here, not in the subshell below
    tag=$(with_token ls-remote --tags --refs "$REPO" 'refs/tags/rel/*' 2>>"$LOG" | sed 's|.*refs/tags/||' | sort -V | tail -1) || die "cannot read the squad repository with the read-only token"
    [ -n "$tag" ] || die "no squad release exists yet (no rel/* tag on GitHub)"
    ok "check only: newest release $tag (signature is checked at install); installed: $(x=$(now_on); echo "${x:-none}")"
    return
  fi
  as_sam mkdir -p "$SRC" "$CFG"
  printf '%s\n' "$SIGNERS" | as_sam sh -c "cat >$CFG/allowed_signers.new && mv $CFG/allowed_signers.new $CFG/allowed_signers"
  [ -d "$SRC/.git" ] || { quiet as_sam git init -q -b main "$SRC"; quiet as_sam git -C "$SRC" remote add origin "$REPO"; }
  install -d -o root -g "$U" -m 750 "$REL"; printf '%s\n' "$SIGNERS" >"$REL/allowed_signers"
  [ -d "$REL/git" ] || quiet rgit init -q --bare --template= "$REL/git"
  with_token -C "$REL/git" fetch --quiet --no-tags "$REPO" 'refs/tags/rel/*:refs/tags/rel/*' >>"$LOG" 2>&1 \
    || die "cannot fetch the squad releases: token expired, or a published tag was changed (details in the VM: $LOG)"
  tag=$(newest_signed)
  quiet rgit -C "$REL/git" bundle create -q "$REL/release.bundle" $(rgit -C "$REL/git" for-each-ref --format='%(refname)' 'refs/tags/rel/')
  quiet as_sam git -C "$SRC" fetch --quiet --no-tags "$REL/release.bundle" 'refs/tags/rel/*:refs/tags/rel/*'
  ok "release $tag: signature is mine"
  quiet as_sam git -C "$SRC" checkout -q --detach "refs/tags/$tag"
  home_folder "$SRC/templates/agent-home"
  installer claude https://claude.ai/install.sh bash
  installer codex https://chatgpt.com/codex/install.sh sh
  ok "Claude Code $(as_sam claude --version 2>/dev/null | head -1), $(as_sam codex --version 2>/dev/null | head -1)"
  # Skip Claude Code's first-run screens; the Lead starts without a person at its terminal.
  as_sam python3 - "$H/.claude.json" <<'PY'
import json, os, sys
p = sys.argv[1]
d = json.load(open(p)) if os.path.exists(p) else {}
if not d.get("hasCompletedOnboarding"):
    d["hasCompletedOnboarding"] = True
    with open(p + ".new", "w") as f:
        json.dump(d, f, indent=2)
    os.chmod(p + ".new", 0o600)
    os.replace(p + ".new", p)
PY
  [ -z "$AGENT_BROWSER" ] || node_browser  # the ops VM has none
  as_sam ln -sfn "$CFG/current/bin/squad" "$H/.local/bin/squad"  # dangling until the first deploy below
  if [ "$(now_on)" != "$tag" ]; then
    quiet as_sam python3 "$SRC/tools/squad" deploy --release "$tag"
  fi
  quiet as_sam squad release enforce on
  [ "$(now_on)" = "$tag" ] || die "squad is not on $tag after the deploy"
  quiet as_sam squad smoke
  ok "squad: $tag, smoke test passed"
}
main </dev/null
exit
