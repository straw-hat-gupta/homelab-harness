# tools: small scripts that agent squads and their owner use on the homelab today

These scripts stand on their own. They are not part of the Stage 1 harness in `homelab_harness/`, and merging the two is a later project ([ADR-0014](../docs/adr/0014-standalone-homelab-tools.md)).

| Folder or file | What it gives |
| --- | --- |
| [`lab/`](lab) | A shared test VM. Any squad may run throwaway containers there with `lab`, without asking anyone |
| [`desk/`](desk/README.md) | `homelab`: a project squad asks the homelab squad for something on the real homelab |
| [`ops/`](ops/README.md) | `ops`: the only way the homelab squad changes anything, with the owner's approval; also new workboxes |
| `project-add` | The owner's one command to add a project |

## Settings

Nothing about a real homelab is in this repository. The owner's values are in `~/.config/homelab/settings.json` (mode 600); [`settings.example.json`](settings.example.json) shows the shape. It holds no secrets.

## Add a project

On the owner's Mac:

    tools/project-add NAME --on MACHINE --may ask,deploy,test-on-homelab --repo OWNER/NAME

It makes the project's area in the lab, registers it at the request desk and clones the code. The machine's GitHub token must reach the repository first. `--may` is what the project may *ask for*; a real change still needs the owner each time. It prints the command that starts the squad. `--remove` takes it away again, `--list` shows what is there.

## Order on an empty homelab

1. `lab/lab-build`, then `lab/lab-build join`, `projects`, `clean` and `rights`.
2. `ops/install`, at once `ops/install --mac`, then `ops/agents`.
3. `desk/install`.
4. `project-add` for each project. It connects the machine the first time.

Every installer has `--check` and, except `ops/agents` and `project-add`, `--undo` or `remove`.

## Tests

`python3 -m unittest discover -s tools/tests` needs no network. `ops/README.md` describes the container rig for the installers, accounts and permissions. `tests/lab-live.sh PROJECT` runs on a connected machine against the real lab.
