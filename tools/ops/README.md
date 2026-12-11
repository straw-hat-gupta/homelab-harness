# ops: the approved way to change the homelab

The tools on the ops VM that hold the limited Proxmox token, and the owner's commands on the Mac. Agents on that VM can read, start a VM and take a snapshot. Everything else stops and waits for `ops-approve` on the owner's Mac.

| File | Goes to | Does |
| --- | --- | --- |
| `ops-apply`, `newvm.py`, `guest/` | ops VM | Checks, asks for approval, calls Proxmox; makes new workboxes. Agents run it as `ops` |
| `pve-read` | ops VM | One GET from the Proxmox API with the read-only token |
| `ops-approve` | Mac | Shows what one request will do and approves exactly that |
| `vm-connect`, `owner-setup`, `squad-release` | Mac | Finish a new workbox; the owner's one-time secrets; sign a squad release |
| `agents` | Mac | Puts Claude Code, Codex, the GitHub tool and the newest signed squad release on the ops VM itself |
| `config.py` | Mac | Makes the VM's files from the private settings file |
| `install` | Mac | Installs, compares (`--check`), goes back (`--undo`), copies the Mac commands (`--mac`) |

## How an approval works

A request holds the command and the lines the owner sees. `ops-approve` calculates a hash over both and root writes it on the VM. `ops run NUMBER` accepts it once, for one hour. Before it does anything it makes the lines again from the live state; if the VM has another name, node, size or snapshot by then, it refuses and a new request is needed.

## Settings

Nothing about a real homelab is in this folder. `config.py` reads the private settings file and lists the optional settings at the top of the file. `/etc/ops/homelab.json` is the result.

## Install

`./install`, then at once `./install --mac`: the old `ops-approve` refuses requests of the new version. `./install --check` shows any difference. Tokens are never read, moved or shown by the installer.

### New VM

Needed once, in `/etc/ops` on the ops VM (owner `opsbroker`, mode 0400); `--check` says which are missing:

1. `write.token` and `read.token`: Proxmox API tokens, the first limited to pool `managed` and the lab, the second read-only. The user's own copy of the second is `~/.config/proxmox/read.token`.
2. The write token may use the guest agent in pool `managed`.
3. The workbox template is in pool `managed`.
4. `vm-ssh-keys.pub`: public keys of the owner's devices.
5. `tailscale-oauth.json`, `squad-release.token`, `allowed_signers`: made by `owner-setup`.

## The squad on the ops VM

`./agents` installs or updates its software; `./agents --check` changes nothing. Then `vm-connect OPS-VM-NAME` hands over the Claude token and signs Codex in. Neither starts a squad: the owner does that with `squad up`.

## New workboxes

`ops vm-create NAME purpose="..."` shows a plan and asks for approval; run it again afterwards. `ops vm-home NAME` installs squad and the agents. `vm-connect NAME` on the Mac finishes it. A workbox starts empty.

## Tests

`python3 -m unittest discover -s tools/tests` needs nothing. The full rig needs Docker and a copy of the squad repository:

    RIG_TMP=/some/empty/folder tests/rig/up.sh SQUAD_REPOSITORY
    RIG_TMP=/some/empty/folder tests/run.sh

It runs the real installer, users and permissions in containers against a fake Proxmox and Tailscale with invented addresses. Set `RIG_TMP` to a new folder when the certificate's addresses change.
