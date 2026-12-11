# desk: how other squads ask for something on the homelab

A workbox sends a request over SSH to the ops VM and gets an answer. Its key can do one thing: talk to the desk. Neither side gets a login on the other.

| File | Runs on | Does |
| --- | --- | --- |
| `homelab` | workbox | `ask`, `deploy`, `test-on-homelab`, `status`, `result`, `cancel`; a timer runs `sync` every two minutes |
| `desk` | ops VM, account `desk` | Receives, checks and stores requests; the homelab squad reads and answers them |
| `desk-notify` | ops VM, the squad's user | Tells the Lead once about each new request |
| `sshd_config`, `desk-sshd.socket`, `desk-sshd@.service` | ops VM | A second SSH server, on the Tailscale address only; one process per connection, at most 4 connections per machine |
| `homelab-lead.service` | ops VM | Starts the Lead again after a restart, unless its Space was stopped on purpose |
| `install`, `client-install` | Mac | Install, `--check`, `--undo` |

## Install

1. `tools/ops/install`, then `tools/desk/install`.
2. `tools/desk/client-install MACHINE`. It prints the machine's public key.
3. Put that key in the settings as `machines.MACHINE.desk_key`, and run `tools/desk/install` again.
4. `tools/desk/client-install MACHINE --check` tries the whole way.

The network must allow the workbox to reach the ops VM on `ops.desk_port`. A new project, or more rights for one, is a change in the settings file and `tools/desk/install`.

`tools/desk/install --undo` puts the programs back one version, after the first install to no desk at all. The list of machines, keys and rights is always the one in the settings file now. Requests, the host key and the account stay.

## What protects it

- The key decides which machine is asking. `/etc/ops/desk.json`, which only root can change, says which projects live there and what each may ask for.
- No shell, terminal, file transfer or forwarding. Account `desk` has no password, no key file and no token. Its service can write only `/var/lib/desk` and talk only to Tailscale addresses.
- A request is data. Every field is checked and nothing in it is run. Hidden and control characters are removed before the check for secrets, so they cannot hide one.
- The code must be a complete Git bundle of exactly the commit the request names. It is never unpacked here.
- Limits: 5 open requests per project, 40 a day and 2 connections at once per machine, 50 MB of code, 5 MB per answer, 30 days. Closed requests lose their code at once. The desk keeps 2 GB of the disk free.
- Requests are sorted by when they arrived, not by their number, which the sender chooses.
- The homelab squad can read and answer, but not send a request in a workbox's name.

**Limits of this.** All squads on one workbox share one key, so they can pretend to be each other. The check for secrets finds known forms only. The desk does not approve anything: real changes go through `ops-approve`.

## Tests

`python3 -m unittest discover -s tools/tests`. With the rig of `tools/ops` up, `tools/desk/tests/run.sh` tries the real installer, SSH server and services in containers.
