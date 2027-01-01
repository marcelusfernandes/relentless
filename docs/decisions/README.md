# Decision records

First-class Relentless practice. **Read `docs/decisions/` before planning or implementing.** Agents start here to navigate decisions.

Append-only history: `docs/decisions/log.jsonl` (one JSON object per line). `## Decision` shows only the current decision; history lives in the log. Orchestrator commits ADR rewrites and log lines on the **same branch where the decision was taken** and ships them with that PR (before review when the decision precedes review).

Two layers:

| Kind | Path | Human gate? | When |
|------|------|-------------|------|
| **ADR** | `docs/decisions/adr/NNNN-<slug>.md` | **Yes** — explicit owner OK via `/decide`. Silence ≠ approval. | Architecture, public contract, merge/security policy, durable product choice |
| **Note** | `docs/decisions/notes/YYYY-MM-DD-<slug>.md` | **No** | Measured behavior kept on purpose; author doctrine; non-contract scope clarifications |

## ADR vs note
- Changes how the system is built or what it promises externally → **ADR** + human gate.
- Records what the code already does and marks it intentional → **note**.
- Unsure → start a note; promote to ADR if a contract appears.

## Lifecycle (durable human decisions)
1. Agent drafts `decision-request` (numbered options with pros/cons) and may pre-create `docs/decisions/adr/NNNN-<slug>.md` with **Status: proposed**.
2. The orchestrator asks on the issue → `human:pending` + `state:blocked`.
3. The human types `/relentless:decide <issue> <option>` in Claude Code or confirms on the local board. A plain comment on the issue does not change the label. Agents do not record the answer.
4. The label becomes `human:decided`. With `--adr <path>` added to the command in Claude, the ADR **Status** also becomes **accepted** and the issue comment links the ADR. After the plain command or a board decision, the ADR stays **proposed** until the orchestrator marks it accepted. Among the agents only the orchestrator does that, and only when the human's decision is recorded on the issue or its native parent: the record posted by `/relentless:decide` or by the board, which names `decider.name` and the option, plus the `human:decided` label. A plain comment, a chat message, or the label alone is not enough. It copies what the human decided without choosing, reinterpreting, or adding to it. If `--adr` already accepted the ADR, it only completes the log and the index. `## Decision` shows only the current decision; history lives in the log.
5. Implementer/planner **read ADRs** before touching a decided area. Reviewer **requires** PRs that touch a decided area to reference the ADR path in the PR body or commits.

## Index
Keep the bullet list below current when adding records.

### ADRs
- [ADR 0003 — CI quota exhaustion falls back to local checks run by merge-if-ready](adr/0003-ci-quota-local-checks.md) — accepted
- [ADR 0002 — Decision records are first-class](adr/0002-decision-records-first-class.md) — accepted
- [ADR 0001 — Worktree per writer](adr/0001-worktree-per-writer.md) — accepted

### Notes
(none yet)

## Helpers
```bash
core/scripts/new-adr.sh --workdir . --title "…" --slug worktree-per-writer [--issue N]
```
