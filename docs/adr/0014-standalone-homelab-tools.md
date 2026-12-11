# ADR-0014: Standalone homelab tools for agent squads, beside the harness

- **Status:** accepted by the owner, 2026-12-10, for the tools in `tools/`.
- **Scope:** scripts used by agent squads now. No change to the Stage 1 harness, its contract or its acceptance gates.

## Decision

Keep the scripts that let agent squads test on, ask for and change a homelab in this repository under `tools/`, as separate small programs. `homelab_harness/` does not import them and they do not use it. Merging both into one tool is a later project with its own decision. Until then neither is evidence for the other.

Three parties, three programs:

- **Any squad** may use the shared lab (`lab`): containers in its own Incus project on one test VM, with limits and no way to the home network.
- **A project squad** has no rights on the homelab. It sends a request (`homelab`) to the desk of the one homelab squad.
- **The homelab squad** changes things only through `ops-apply`, which holds a limited Proxmox token that the agents cannot read.

## Safety

| Rule | Here |
|---|---|
| S1, S3, S5 | Every change with consequences stops as a stored request that lists what will happen. The owner approves exactly that text. It works once, within one hour, and is checked again against the live state |
| S2 | The approval file is written by root through the Proxmox host from the owner's computer. No account on the ops VM can create it |
| S4 | Which actions need approval is fixed in the code. Text from a request or a model cannot change it |
| Secrets | Tokens are readable by one service account. Requests that look as if they hold a secret are refused |

**Where this is weaker than S1.** Starting a managed VM, taking a snapshot and starting the test VM run without approval. They are logged and cannot delete anything. The harness itself gets no such exception: in Stage 1 and later, S1 holds without it.

A request, its code and its text are untrusted. The desk stores them and never unpacks or runs them.

## Limits

Agents on one machine run as the same user, so one project's agents can read another's files there, and the desk knows machines, not squads. Agents in automatic mode are not in a sandbox. `lab` and `homelab` run outside an agent's sandbox, so they trust nothing in the folder they are started in.
