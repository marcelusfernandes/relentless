---
name: human-gate
description: Block work pending a human decision. The orchestrator posts the question, the options, and a recommendation, and sets human:pending plus state:blocked. Workers never add those labels. Durable choices draft a proposed ADR.
---

# Human gate

## Required comment
Follow `core/templates/decision-request.md` (question, numbered options with pros/cons, recommendation).

## Durable decisions → ADR
If the options change architecture, a public contract, merge/security policy, or another rule that should outlive the issue:
1. Create a **proposed** ADR before or with the request:
   `core/scripts/new-adr.sh --workdir . --title "…" --slug … --issue N`
2. Mention the path in the decision-request body (`Proposed ADR: docs/decisions/adr/NNNN-….md`).
3. The **human** resolves it, not the agent. Agents never add `human:decided`. `/relentless:decide <issue> <option> --adr <path>` in Claude also accepts the ADR. After the plain command or a Relentless board decision, the ADR stays proposed until the orchestrator marks it accepted.
4. Only the **orchestrator** does that, and only when the human's decision is recorded on the issue or its native parent: the record posted by `/relentless:decide` or by the board, which names `decider.name` and the option, plus the `human:decided` label. A plain comment, a chat message, or the label alone is not enough. It copies the option the human chose, or the decision the human wrote, without choosing, reinterpreting, or adding to it. If `--adr` already accepted the ADR, it only completes the log and the index. Workers never change an ADR's status.

## Flow
Workers report what needs deciding, the options with their impacts, and a recommendation. They never add `human:pending` or `human:decided`.

1. The orchestrator posts the comment and sets `human:pending` plus `state:blocked` (one `state:*` only), then moves on to another ready issue.
2. The human records the decision with `/relentless:decide <issue> <option>` in Claude or in the Relentless board, and the label becomes `human:decided`. Codex has no prompt hook for the command. The orchestrator resumes from the recorded decision.
3. A comment on the issue can add context, but by itself it records nothing and changes no label. Agents post with the same GitHub account as the human, so a comment alone does not prove who decided.

## Human decisions
- If a human decision is needed, report to the orchestrator what needs deciding, the options with their impacts, and your recommendation. Never add `human:pending` or `human:decided`.
- Outside the orchestrator's list of human waits, do not pause for a human; report back.
