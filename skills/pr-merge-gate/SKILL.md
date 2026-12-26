---
name: pr-merge-gate
description: Final orchestrator step after isolated review — resolve merge:auto/human, require CI + review:approved, merge commit or post ready-to-merge. Retargets stacked PRs before branch delete.
---

# PR merge gate (orchestrator FINAL step)

This skill applies when `layers.review` and `layers.merge` are on. With `layers.merge` off, stop at `state:review` and a human merges. `merge:auto` has no effect while the merge layer is off.

After the **isolated** reviewer returns and you run `apply-review-verdict.sh`:

## Sequence when those layers are on
1. Implementer stops at `state:review` — **never** self-reviews or applies `review:approved`.
2. **Orchestrator** builds bundle and spawns isolated reviewer (prefer `run-isolated-review.sh --also-merge`).
3. `core/scripts/apply-review-verdict.sh --repo … --issue … --pr … --verdict approved|changes_requested`
   - `approved` → `review:approved` + `state:review`
   - `changes_requested` → **`state:in-progress`** (implementer resumes)
4. **If approved → run merge-if-ready** (do not stall):
   ```bash
   core/scripts/merge-if-ready.sh --repo OWNER/NAME --pr N --issue N
   ```

## merge-if-ready behavior
- Mode: issue `merge:auto` / `merge:human`, else `.relentless/config.json` → `merge.default`.
- Refuses while `human:pending` is open on the issue, the PR, or a linked issue.
- Requires `review:approved` and CI green on the PR **head SHA**.
- The latest `relentless:review-verdict` comment must record that full `headRefOid`. No SHA refuses the merge. A different SHA removes `review:approved` and refuses.
- **auto:** retarget open PRs whose base is the head branch onto the PR base (usually `main`) → `gh pr merge --match-head-commit <reviewed head SHA>` with the method the repo allows → delete branch only if no dependents remain → verify the issue closed as completed → reconcile `state:done` and the native epic parent → 🤖 merged comment. Do not merge without `--match-head-commit`.
- A behind or conflicting head is updated by merging the base into the PR branch (never rebase, never force-push), at most twice. QA (when that layer is on) and review must run again before the next merge. Still behind or conflicting after two updates: the script asks for a decision and does not merge.
- **human:** post 🤖 ready-to-merge comment and **wait** (do not merge).

After an external merge, verify GitHub closed the issue as completed and run `reconcile-issue.sh --repo OWNER/NAME --issue N`. The merge and closure are distinct GitHub events.

## Helpers
- `run-isolated-review.sh` — bundle + nested reviewer (stdin) + apply + optional `--also-merge`.
- `wait-ci.sh --repo … --pr N` — foreground poll. Exit 0 green, 1 real failure, 3 still pending (re-run on the next step), 4 `CI unavailable (quota)` (do not retry CI). Do not background it. On exit 4, `merge-if-ready` itself runs `checks.install`, `checks.lint`, `checks.typecheck`, `checks.test`, and `checks.build` in a clean worktree at the PR head. A local failure is exit 1. `merge:auto` may merge after a pass and posts `<!-- relentless:local-checks -->` plus label `ci:local`. `merge:human` does not merge.
- `comment-agent.sh` — 🤖 + authorship marker without heredoc pain.
- `build-review-bundle.sh` — issue, QA and filtered diff. Pass the consumer checkout as `--workdir` so Git can read `linguist-generated` at the PR base. The bundle summarizes generated files and skips lockfiles.
