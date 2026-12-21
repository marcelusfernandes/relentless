# Changelog

## 2.2.0

Approved parity behavior from pull request #50.

- Decision requests are posted with the options and a recommendation. `clear-answered-pending.sh` clears a leftover `human:pending` after `human:decided`.
- Planning is idempotent: it reuses a milestone by title, a linked epic by goal (open or closed), and a sub-issue by key or title slug, including under a sibling epic.
- Resume after `human:decided` lists linked work, records the plan checklist, and opens a pull request without creating a second one.
- Stalled and ready issue guards, plus the implementer no-repeat rule, stop a wave from claiming the same issue again.
- Review does not start without an open pull request, a passing QA result when that layer is on, and tests that passed on the head. Fix passes stop at their limit.
- Merge refuses while `human:pending` is open, pins `gh pr merge` with `--match-head-commit`, and updates a behind or conflicting branch by merging the base in (never rebase, never force-push) at most twice.

## 2.1.0

Lightweight issue triage in the orchestrator brief. Commit `6f8f513` (`feat(core): add lightweight issue triage to orchestrator brief`) landed on `main` after `v2.0.0` without a version bump. This release labels that commit `2.1.0`.

- The orchestrator triages each ready issue before claiming it or creating a branch. Routes are checked in this order:
  1. Already decomposed: an issue that already has sub-issues is never re-triaged. It is only tracked until its sub-issues are done and `close-epic.sh` closes it. This is verifiable on GitHub, so reconciliation never dispatches the planner twice on the same issue.
  2. Respond without code: questions, duplicates, shipped work, and non-actionable issues get a comment and leave `state:todo` (closed as `state:done` when unambiguous, otherwise `human:pending` plus `state:blocked`).
  3. Spec or decompose: oversized issues, ambiguous acceptance criteria, or durable forks go to the planner first. If the planner creates neither sub-issues nor an ADR, the issue moves to `human:pending` plus `state:blocked`.
  4. Implement directly: clear single-PR scope goes to the implementer.
- The Codex orchestrator brief mirrors the Markdown brief. The agent brief parity test checks that the triage lines are present in both, appear before the claim step, and keep that route order.
- No changes to core schemas, labels, scripts, or hooks.

Documentation that also landed on `main` after the `v2.0.0` tag (`5e94137` through `602f25e`, pull request #42) aligns the user docs with published 2.0.0, including the Codex 0.165 marketplace `--ref` pin and the layers-off merge line. Those commits do not change runtime behavior.

## 2.0.0

Published release notes: https://github.com/marcelusfernandes/relentless/releases/tag/v2.0.0
