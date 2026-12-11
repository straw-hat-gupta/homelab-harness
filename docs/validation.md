# Documentation checkpoint validation

Validated on 2026-11-20 for the reconciliation branch based on `a97f2aacd611f0a6b666f336fda57fad88c27080`. These checks establish the documentation-only tree and its preservation/consistency; they do not establish runtime or cluster capability.

| Check | Result |
|---|---|
| Preserved implementation | Remote `archive/pre-cli-restart-2026-11-20` resolves to the exact base commit; every one of the 296 retired paths matches that preserved tree. |
| Tracked inventory | 48 files: 44 Markdown documents plus LICENSE, NOTICE, .gitignore and .gitattributes. No source, tests, fixtures, locks, deployment/build configuration, assets or executable workflows. |
| File format/mode | All tracked files are non-executable text. |
| Historical/legal preservation | All nine v0 archive documents and LICENSE/NOTICE match the base byte-for-byte. |
| Relative links | 139 repository-relative Markdown links resolve; 0 broken. |
| Heading anchors | All 6 local heading links resolve. |
| Markdown structure | 21 tables in non-v0 documents have consistent columns; link/fence structure checks pass. |
| Safety contract | All ten S1–S10 rows match the previous contract verbatim; accompanying Stage 1 rules prohibit target writes/native-tool bypass and disable automatic approval. |
| Reliability ledger | R-01–R-46 retain their IDs/intent; R-47–R-53 cover runtime isolation/lifecycle. All implementation evidence is explicitly unimplemented, not copied historical coverage. |
| Active-direction review | Runtime owns login/loop/native history; service owns lab tools/context/policy/lifecycle; Mac remains thin. Proposed choices and future intentions are labelled. Old platform blueprints/ADRs remain only in preserved history. |
| Added-document credential scan | No high-risk literal token/private-key matches. Heuristic review only, not a full secret scanner or a guarantee. |
| Whitespace | `git diff --check` / staged equivalent clean. |
| Vendor references | Programmatic Claude CLI/auth conditions and Codex App Server/local-provider docs opened on 2026-11-20. This verifies documentation sources, not an integration. |

Temporary validation tooling ran outside the committed tree. There is intentionally no executable checker or application CI configuration at this checkpoint. External historical links were not exhaustively fetched; relative-link results do not imply external availability.

## Not run or claimed

No runtime integration, model login, paid inference, live-lab operation, deployment, database reset or deletion of owner credentials/untracked work was performed. Application pytest/lint/type checks, frontend/browser checks and container builds are inapplicable because their source/configuration was intentionally retired together. Prior 704-test results belong to the preserved implementation and are not coverage of this checkpoint.

All [Stage 1](stage-1.md) acceptance remains outstanding. When code returns, add the scoped automated checks and separate owner-lab evidence required by that increment.

## Host-availability follow-up, 2026-11-20

Documented the maintainer's required later hosting-node recovery goal in future intentions, roadmap and R-54, with an Unreleased changelog entry. Validation: 48 docs/legal/metadata files; all 142 relative links, 7 local heading anchors and 22 non-v0 tables pass; diff whitespace clean. Stage 1, safety and secrets files are unchanged. Proxmox's HA documentation was consulted for the migration-versus-recovery distinction. No HA, migration, storage, fencing, failure test or live infrastructure change was performed; the requirement is not implemented.


## Stage 1A SDK fixture prototype, 2026-11-20

The documentation reset/host-recovery records above describe earlier checkpoints. This authorized implementation branch adds only a guest-local runtime proof. SDK 0.2.187 includes official Claude Code 2.1.330; only version/help metadata and installed SDK control code were inspected, with no model request or credential-cache access.

| Check | Result |
|---|---|
| Fresh locked environment | Python 3.13, uv sync --frozen passes. SDK/MCP plus scoped development dependencies only. |
| Automated tests | 36 tests pass with warnings treated as errors: fake runtime workers, actual MCP stdio and actual SQLite. Native hook enforcement and history are not established by these tests. |
| Lint/format/types | Ruff check/format pass; Pyright strict reports 0 errors. |
| Dependencies | Exact exported runtime graph: pip-audit reports no known vulnerabilities. The tool warns about no-deps usage; export already includes the complete locked transitive graph/hashes. This does not scan the bundled native binary. |
| Documentation | Relative-link/heading/table checks, whitespace, unchanged safety/secrets and archive/legal preservation checked for this increment; final counts recorded below. |
| Reuse | Archived CLI, MCP boundary and audit validation inspected. No old source restored; HTTP/platform/DB/vault dependencies not adopted. |
| Live evidence | Not run: native subscription login/inference, actual SDK tool/hooks/history/cancellation, Ubuntu guest install, Proxmox, network pairing or deployment. |

The owner-run procedure is [getting started](getting-started.md). All Stage 1 acceptance boxes remain unchecked. Pre-inference context quotas, future broker OS isolation, native transcript retention/export and actual child-process behavior remain explicit gates. No lab credentials may be supplied. CI runs fixture checks only; its result is recorded in the PR after publication. Documentation-only inventory counts above do not describe this new implementation tree.

Final local inventory/check: 64 tracked files; 172 repository-relative links, 7 local heading anchors and 24 non-v0 tables pass. Safety/secrets, all nine v0 documents and LICENSE/NOTICE match main. Diff whitespace, CLI help, locked sync, Ruff and strict Pyright pass. Local automated suite: 36 passed with warnings treated as errors. No live runtime or lab capability is claimed.

## Standalone tools in `tools/`, 2026-12-10

These results are about the scripts in `tools/` only. They are not Stage 1 evidence.

| Check | Result |
|---|---|
| Unit tests | 37 pass: `python3 -m unittest discover -s tools/tests` |
| Container rig | `ops` 193 and `desk` 67 checks pass, with the real installers, accounts, sudo rules and SSH server on Ubuntu 24.04, and a fake Proxmox |
| Review | A second agent that did not write the code reviewed permissions and access and repeated its attacks after the fixes. Open items are in the pull request |
| Owner's lab | Installed with approval. From a workbox: an allowed question was answered; a forbidden action, an unregistered project and a text with a password were refused; the desk's key gave no shell, terminal, forwarding or file copy. On the ops VM: protected machines, `sudo`, the token and the approval folder were refused |
| Not tested | A restart of the ops VM with a running squad, a second workbox on the real network, and a squad that uses these tools in real work |
