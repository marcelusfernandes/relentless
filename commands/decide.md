---
description: The human types this command in Claude to record the chosen option for an issue. Agents do not record it.
argument-hint: "<issue-number> <option-number> [--adr <path>]"
---

# Human records the decision

The human types `/relentless:decide <issue> <option>` (or `/decide <issue> <option>`) in Claude, for example `/relentless:decide 12 1`, or confirms the decision in the Relentless board. Either one posts the decision on the issue, and the label becomes `human:decided`. Agents do not record that answer and do not add the label.

A comment on the issue can add context, but by itself it records nothing and changes no label. Agents post with the same GitHub account as the human, so a comment alone does not prove who decided.

`/relentless:decide <issue> <option> --adr <path>` in Claude also accepts that ADR. After the plain command or a board decision, a proposed ADR stays **proposed** until the orchestrator marks it accepted from the recorded decision.

## Who does it

- The human, never an agent.
- **Claude:** a UserPromptSubmit hook records the decision when the human types the command with the issue and the option. Any other typed answer is not recorded.
- **Codex:** there is no prompt hook for this command, and commands have no TTY, even in the interactive TUI. The human uses the Relentless board, or the command in Claude.

## Human decisions
- If a human decision is needed, report to the orchestrator what needs deciding, the options with their impacts, and your recommendation. Never add `human:pending` or `human:decided`.
- Outside the orchestrator's list of human waits, do not pause for a human; report back.

## Do not
- Record the answer from an agent role
- Mark an ADR accepted, unless you are the orchestrator and the human's decision is already recorded on the issue or its native parent: the record posted by this command or by the board, plus the `human:decided` label. Copy what the human decided; do not choose, reinterpret, or add to it
- Pass `--status accepted` to `new-adr.sh` (ADRs are created **proposed**)
