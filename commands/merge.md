---
description: After isolated review:approved + CI green, run merge-if-ready (auto merge commit or human ready-to-merge)
argument-hint: "<pr-number> [issue-number]"
---

# /merge

Run this when `layers.merge` is on (it also needs `layers.review`). With the merge layer off, a human merges, and `merge:auto` has no effect.

Final orchestrator step. Do **not** run from the implementer session. The script refuses while `human:pending` is open, passes `--match-head-commit` for the reviewed head, and merges the base into a behind or conflicting branch (never rebase, never force-push) at most twice before QA and review run again.

```bash
core/scripts/merge-if-ready.sh --repo OWNER/NAME --pr $1 --issue ${2:-}
```

See `skills/pr-merge-gate` and `docs/harness-profiles.md`.
