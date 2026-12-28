# Changelog

## Unreleased

## 2.5.0

- Comment on issues and confirm decisions from the local board using your active GitHub CLI account (#61, #62). Open the board in a checkout with a GitHub `origin`. No Cloud service, bot or bootstrap is required. Other repositories in the picker stay read-only. Use `--read-only` to disable publishing entirely.
- Review a numbered choice or write your own decision, including when the issue description is the only request. A confirmed answer replaces `human:pending` with `human:decided` and returns the open issue to `state:todo`. Discussion leaves labels unchanged. If the label update fails, retry it without reposting the answer.
- With trusted hooks enabled, the next prompt or Bash tool completion in a compatible session for the same repository can surface a link to the new comment or decision. The notice does not start a session or authorize work. [Board guide](core/board/README.md)

- `AGENTS.md` keeps the always-on doctrine. Bootstrap, plugin install, upgrade, and headless CLI notes moved to `docs/setup.md`.
- CI cancels superseded pull-request runs, runs `push` on `main` and version tags, and skips a LICENSE-only change.

## 2.4.0

- The local issue board is available through `/relentless:board` in Claude Code, the Relentless `board` skill in Codex and `core/scripts/board.sh` from a project checkout (#57). It can detect GitHub's `origin`, show multiple explicitly configured repositories or run a standalone demo.
- GitHub views are read-only by default. A configured Relentless Cloud project can opt in to comments and confirmed decisions. The board runs locally with Python 3.9+ and does not require bootstrap. [Board guide](core/board/README.md)
- Installation examples now pin `v2.4.0`. The README documents marketplace updates and how to refresh plugin-managed files in existing projects.

## 2.3.1

- The orchestrator verifies that GitHub closed an issue as completed before setting `state:done`. For work that needs no PR, `complete-issue.sh` checks the recorded outcome, pending decisions and linked work before closing the issue (#53, #54).
- After a manual closure or external merge, `reconcile-issue.sh` repairs stale state labels on completed issues and checks whether their native parent epics can close. It preserves human decisions, review labels and other closure reasons.
- The installation examples for Claude Code and Codex now pin v2.3.1. Existing projects can refresh plugin-managed Codex briefs with `bootstrap.sh --upgrade --apply`.

## 2.3.0

- Review bundles replace diffs marked `linguist-generated` at the PR base with a path and line counts. The reviewer can check regeneration evidence without loading the generated content. A failed diff download stops the review (#30).
- The implementer hook now recognizes `gh -R OWNER/REPO pr merge`, a PUT to the GitHub pull request merge endpoint, and `cd --` into a marked worktree. An orchestrator in the primary checkout can still merge (#36).
- The setup and upgrade guides explain optional files, how to resume linked work, and which checks gate review and approval.

## 2.2.0

Approved parity behavior from pull request #50.

- Decision requests are posted with the options and a recommendation. `clear-answered-pending.sh` clears a leftover `human:pending` after `human:decided`.
- Planning is idempotent: it reuses a milestone by title, a linked epic by goal (open or closed), and a sub-issue by key or title slug, including under a sibling epic.
- Resume after `human:decided` lists linked work, records the plan checklist, and opens a pull request without creating a second one.
- The ready and stalled issue helpers identify candidates and stalled work. The implementer brief prohibits repeated claims in the same wave.
- Moving an issue to review requires an open pull request. The review helper checks QA when enabled. Approval requires passing tests on the current head. Fix passes stop at their limit.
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
