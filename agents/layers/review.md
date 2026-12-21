<!-- relentless:owned -->
# Layer: review

## Orchestrator
- When the work is ready (after QA when `layers.qa` is true), set `state:review` and spawn the `reviewer` subagent in a fresh context. Give it the issue and PR numbers and the issue's context; never the implementer's reasoning, chat, or report.
- You may steer the reviewer with questions about the issue or the diff, never with arguments for approval.
- Apply its verdict with `apply-review-verdict.sh`. The reviewer never applies labels.
- `set-state.sh` to `state:review` is refused without an open pull request that closes the issue.
- `apply-review-verdict.sh` refuses `approved` unless tests passed on the head SHA and the diff does not change how tests run. Past the changes_requested limit it asks for a decision and does not send the implementer back.
- When `layers.qa` is true, spawn the reviewer only after the QA section is filled and passing. `run-isolated-review.sh` refuses before that.
- On `changes_requested`, set `state:in-progress` and resume the same implementer on the same branch; review again after its next push. Do not resume when the verdict script asked for a decision.

## Implementer
- On round 2, read the latest `relentless:review-verdict` comment on the PR, address every blocker and major before pushing, and reply to each one in the PR.
