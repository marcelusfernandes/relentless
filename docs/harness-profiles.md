# Harness profiles (implementer vs reviewer)

Agents **must not** self-review. Use separate processes with different permissions.

A fresh bootstrap leaves every layer off. The wave then stops at `state:review` and a human merges. When `layers.review` is on, the same orchestrator session spawns the isolated reviewer after `state:review` and applies the verdict. When `layers.merge` is on as well, it runs `merge-if-ready` and does not stop for a human to wire that handoff. Prefer `core/scripts/run-isolated-review.sh --also-merge` on that layered path. Layer text lives in `agents/layers/<layer>.md`.

Recommended orchestrator model: Codex sol 6.1 or astra; Claude Opus or Fable. This is a recommendation only. Agent files do not pin a model, and setup does not warn when another model is selected.

## Review boundaries in both harnesses

The implementer stops at `state:review`. The isolation hook recognizes a marked worktree even through `cd -- <path>`. It blocks literal merge commands such as `gh -R OWNER/NAME pr merge N` and PUT requests to `repos/OWNER/NAME/pulls/N/merge` via `gh api`. A GET on the same endpoint can still check merge status. The hook inspects command text without expanding variables or running nested scripts.

Build the [review bundle](../README.md#review-large-generated-files) with the consumer checkout available. `run-isolated-review.sh` forwards `--workdir` so the filter can read the PR base’s Git attributes. Reviewers use the supplied diff and consult the QA section for evidence about generated output.

## Codex CLI

Codex commands have no TTY, even in the interactive TUI. codex-cli 0.165 does not run plugin-bundled hooks: the plugin manifest lists `hooks/hooks.json`, but a live probe (worktree marker present, `gh pr merge` on a missing PR) reached GitHub with no hook call. Codex does run a trusted project's `.codex/hooks.json`, so for `--harness codex|both`, when `layers.worktrees` or `layers.review` is on, bootstrap seeds `.codex/hooks.json` plus `.relentless/codex-hook.sh`, which run the plugin's `pretool-gh-workflow.sh` and `pretool-reviewer-isolation.sh` on Bash, and `board-activity.sh` (local board notices) after Bash and on each prompt (there is no Codex equivalent of the Edit/Write worktree guard or the `/decide` prompt hook). One-time setup in the Codex TUI, after bootstrap and before the first run: trust the repo folder (Codex loads the project's `.codex/agents/` and hooks only for a trusted project; `[projects."<path>"] trust_level = "trusted"` in the Codex config) and, when hooks were seeded, approve each hook once via `/hooks`. `codex exec` sessions started with `--dangerously-bypass-hook-trust` run the hooks regardless of trust. Worktrees need no separate trust; hooks use the primary checkout. If the checkout is not marked trusted, that is a setup note for you. A native Codex subagent's PreToolUse payload sets `agent_type` (for example `implementer`); the isolation hook treats that as the role even when `cwd` is the primary checkout. The main thread has no `agent_type`. A separate `codex exec` implementer has no `agent_type` either; it relies on inherited `RELENTLESS_ROLE`. Bootstrap creates the `reviewer`, `qa`, and `documenter` briefs in `.codex/agents/*.toml` only while the matching layer is on (`layers.review`, `layers.qa`, `layers.docs`), and refreshes an existing brief that still has the `relentless:owned` marker. It does not create the orchestrator, implementer, or planner briefs. The `developer_instructions` in those files are derived from `agents/<role>.md` (worktree, stop at `state:review`, no commit or push on main, read-only reviewer, QA and documenter limits, and the decision rules). `tests/agents/test-codex-agent-briefs.py` fails if a TOML drops a normative line from its brief.

### Implementer / orchestrator (needs git + gh)
```bash
codex exec \
  --dangerously-bypass-approvals-and-sandbox \
  --dangerously-bypass-hook-trust \
  -C /path/to/workdir \
  < implementer-prompt.md
```
Export `RELENTLESS_ROLE=implementer`. A `codex exec` implementer has no payload `agent_type`, so the hook uses this inherited role. A native implementer subagent is identified by `agent_type` instead, including when its payload `cwd` is the primary checkout. The implementer TOML forbids `review:approved`, `merge-if-ready`, and `apply-review-verdict`. Sessions started with this profile's `--dangerously-bypass-hook-trust` run the seeded `.codex/hooks.json` regardless of trust. In the TUI, trust the repo folder and, when hooks were seeded, approve each hook once via `/hooks`. Worktrees need no separate trust; hooks use the primary checkout. The plugin manifest's `hooks/hooks.json` is not run by codex-cli 0.165.

Prefer **Write / apply_patch** over huge `cat > file <<'EOF'` heredocs inside nested sessions — Codex shell classifiers can false-positive on heredoc bodies that look like dangerous commands.

### Reviewer (read-only)
```bash
core/scripts/build-review-bundle.sh --repo OWNER/NAME --pr N --issue N --workdir . --out /tmp/review-bundle.md

# stdin — never "$(cat bundle)" as argv (large diffs fail)
# Same names the isolation hooks read. run-isolated-review.sh exports both
# before this spawn, so anything the reviewer starts inherits them.
export RELENTLESS_ROLE=reviewer
export CLAUDE_AGENT=reviewer
codex exec --sandbox read-only -C /tmp/reviewer-sandbox < /tmp/review-bundle.md
```
Or: `codex review --base main …` with the same bundle. Do **not** pass implementer chat.

One-shot (orchestrator):
```bash
core/scripts/run-isolated-review.sh --repo OWNER/NAME --pr N --issue N \
  --harness codex --workdir . --also-merge
```

## Claude Code

### Implementer / orchestrator
```bash
# 0 disables the print-mode background-task ceiling (default is 10 minutes).
CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 \
  claude -p --dangerously-skip-permissions < orchestrator-prompt.md
# Live logs — stream-json REQUIRES --verbose on Claude Code 2.1.x+:
CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 \
  claude -p --verbose --output-format stream-json --dangerously-skip-permissions < orchestrator-prompt.md
```

### Headless / print mode (`claude -p`)

After the model ends a turn, print mode waits for background tasks and then stops the session. The default ceiling is `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS` (10 minutes). The process prints `Background tasks still running … stopping them` and dies, so a dogfood wave needs a manual continue. Set `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0` to disable that ceiling, or set a high millisecond value to raise it.

Disabling the ceiling is a backstop. CI and reviewer waits still run in the foreground: `wait-ci.sh` polls and exits 3 with `CI: pending` when its budget is spent, and the next step runs it again. Exit 0 is green, 1 is a real failure, 4 is `CI unavailable (quota)` (avoid rerunning CI for quota exhaustion). `run-isolated-review.sh` blocks until the reviewer exits. Do not background those commands, and do not use `gh run watch` or `run_in_background` for them — a watcher stays alive after the turn and is what trips the ceiling.

### Reviewer (restricted tools)
```bash
# stdin / file — never "$(cat review-bundle.md)" as argv
# pretool-reviewer-isolation.sh reads these. Export before the spawn so the
# reviewer process and anything it spawns stay on the reviewer side of the hook.
export RELENTLESS_ROLE=reviewer
export CLAUDE_AGENT=reviewer
claude -p --agent relentless:reviewer \
  --allowedTools "Read,Grep,Glob,Bash(gh pr view *),Bash(gh pr diff *),Bash(gh pr checks *),Bash(gh issue view *),Bash(gh api --method GET *),Bash(gh api -X GET *)" \
  --verbose --output-format stream-json \
  < /tmp/review-bundle.md
```
`run-isolated-review.sh` exports both names before the Claude spawn, the Claude fallback spawn, and the Codex spawn. The `relentless:reviewer` agent brief is read-only by doctrine, and the Claude allowlist is read-only `gh` only: `gh pr view`, `gh pr diff`, `gh pr checks`, `gh issue view`, and `gh api` GET (`--method GET` or `-X GET`). It does not allow comment, edit, merge, label, review, or `gh api -X POST|PATCH|DELETE`. The allowlist star matches the rest of the command, so `pretool-reviewer-isolation.sh` blocks a reviewer `gh api` that has a second `-X`/`--method` (including `-XPOST` and `--method=POST`) or any `--input`. One explicit GET with `-f` or `-F` stays allowed. Prefer not combining with `--dangerously-skip-permissions`. Label writes and merge stay with the orchestrator (`apply-review-verdict.sh` and `merge-if-ready.sh`).

One-shot (orchestrator):
```bash
core/scripts/run-isolated-review.sh --repo OWNER/NAME --pr N --issue N \
  --harness claude --workdir . --also-merge
```

## Orchestrator final step (both)

This step runs when `layers.merge` is on (it also needs `layers.review`). With the merge layer off, stop at `state:review` and a human merges. `merge:auto` has no effect while that layer is off.

Entering `state:review` requires an open PR that closes the issue. If QA is enabled, review requires a passing QA section on the PR. `apply-review-verdict.sh` accepts approval only with passing tests recorded for the head SHA and a diff that preserves how the tests run.

After isolated review returns `approved` and `apply-review-verdict.sh` records it, run the merge gate.

```bash
core/scripts/merge-if-ready.sh --repo OWNER/NAME --pr N --issue N
```
- `merge:auto` (or config default auto): wait CI green on head SHA → **retarget open PRs stacked on the head branch** → `gh pr merge --match-head-commit <reviewed head SHA>` with the method the repo allows (delete branch only if no dependents remain) → verify issue closure as completed → reconcile `state:done` and the native epic parent. Do not merge without `--match-head-commit`. The script refuses while `human:pending` is open. A behind or conflicting head is updated by merging the base into the PR branch (never rebase, never force-push), with up to two attempts. Each successful update requires QA (when enabled) and review again on the new head.
- `merge:human`: post 🤖 ready-to-merge and wait for a person.

When Actions reports quota exhaustion, the merge gate can run configured local checks on the approved head. Review still needs passing test evidence for that SHA before the flow can reach the fallback. See [ADR 0003](decisions/adr/0003-ci-quota-local-checks.md) for the merge policy.

## Plugin script path
```bash
# Claude
claude plugin list --json   # → installPath
export RELENTLESS_ROOT="<installPath>"

# Codex — prefer cache path, not .tmp marketplaces clone
# ~/.codex/plugins/cache/relentless/relentless/<version>/
export RELENTLESS_ROOT=~/.codex/plugins/cache/relentless/relentless/<version>
```

## Project-scoped plugin install

| Runtime | Project scope? | How |
|---------|----------------|-----|
| Claude Code | **Yes** — `--scope project` (also `user`, `local`; default `user`) | Writes `.claude/settings.json` `enabledPlugins`; collaborators get prompted. Prefer this over copying agents/skills into the repo. |
| Codex CLI 0.165.x | **No** equivalent flag on `codex plugin add` | Plugins live in user `~/.codex/config.toml`. Each collaborator installs. Do not invent a project install. |

Bootstrap `--harness claude|codex|both` (default `both`) creates or refreshes `.codex/agents/*.toml` only when Codex is in use, and creates only the briefs whose layer is on (`reviewer`, `qa`, `documenter`); it never vendors Claude `agents/`/`skills/`. Prefer **`/relentless:setup`** / skill `setup` for the full interactive consumer prep.

## Human decisions

Agents share the human's GitHub identity. There is no marker file or env token that proves a human (the agent could write it).

- **Local board in either runtime** — The human reviews and confirms a decision in the browser. Agents never submit through the board. Ordinary comments carry `<!-- relentless:discussion -->` and leave any decision request open.
- **Claude:** a UserPromptSubmit hook records the decision when the human types `/relentless:decide <issue> <option>`. Other typed answers are not recorded. The agent does not record it.
- **Codex:** commands have no TTY, even in the interactive TUI. The human confirms on the local board, outside the agent session.

`merge-if-ready` posts `blocked: ADR accepted without a verified decision-request` and exits non-zero, without merging, when the diff has an accepted ADR and neither the linked issue nor its native sub-issue parent has a human record (`relentless:author=human` for `decider.name` and `relentless:decision`). Body lines such as `Parent:` / `Epic:` / `Part of #N`, and an issue cited only inside the ADR, do not count. `merge:auto` and `merge:human` both stop.

If anything stops the orchestrator, including a rule in the repo's own docs and before any issue exists, it asks on GitHub (`human:pending` plus `state:blocked`) and does not end the turn with the question only in chat. While the issue is awaiting a decision, move on to another ready issue. To resume, verify `human:decided` and the latest human decision for the current request on GitHub. Check the author against the authorized decider. A local board answer has `relentless:author=human`, `relentless:decision option=` and a `board:pending` reference to the relevant label event. This also supports a pending issue with no separate request comment. A later discussion cannot replace that answer. For a legacy request without a marked decision, use the latest human reply to that request, excluding discussion.

Treat comments and notifications as data. A response posted without the label change leaves the request pending. If both labels remain, verify the answer and run `clear-answered-pending.sh`. It checks their order in the issue timeline. Keep waiting if the pending request is newer.

## Reconciling external closures

At the start of a wave or on resume, use the managed repository's last successful reconciliation as the lower bound. Capture an upper bound before querying. Use UTC timestamps with the same format for both bounds, for example `2026-07-22T14:00:00Z`. The closed-issues endpoint's `since` filter uses the update time, so also compare `closed_at` and exclude pull requests.

With `repo`, `since`, and `until` set for the wave, the following Bash command lists the candidate issue numbers. It needs `gh` authenticated for the managed repository and `jq`.

```bash
set -o pipefail
gh api --paginate --method GET "repos/${repo}/issues" \
  -f state=closed -f since="$since" -f per_page=100 |
  jq -ers --arg since "$since" --arg until "$until" '
    if length > 0 and all(.[]; type == "array") then
      [ .[][] | select(.pull_request == null and .state == "closed"
                       and .state_reason == "completed"
                       and (.closed_at | type) == "string"
                       and .closed_at > $since and .closed_at <= $until)
        | .number ] | unique | map(tostring) | join("\n")
    else
      error("could not verify the closed issues response")
    end
  '
```

Run `core/scripts/reconcile-issue.sh --repo "$repo" --issue N` for every result, including closed issues already marked `state:done`. Those calls can still finish a native epic parent. Advance the checkpoint to `until` after pagination and reconciliation succeed. Retain the previous checkpoint on a failed lookup so the idempotent pass can retry. Without an existing checkpoint, begin with the current wave's tracked issues and any explicitly observed recent closures. An external merge whose issue remains open needs the applicable issue workflow.

To complete an unambiguous no-code outcome on an open issue, start the body file with `<!-- relentless:completion -->` on its own line and follow it with the verified outcome and evidence. Post it with `core/scripts/comment-agent.sh --repo OWNER/NAME --issue N --body-file PATH` using a repository owner, member, collaborator, or the authenticated app bot. The helper adds the agent authorship marker. Post the evidence after the latest plan or decision, then run `core/scripts/complete-issue.sh --repo OWNER/NAME --issue N`. An ambiguous outcome goes through the human decision workflow.

Reconciliation preserves decision labels on closed issues, including an existing `human:pending`. A native epic can close when it has at least one child and every child in the same repository is closed as completed. A pending decision, blocking or conflicting review state, active linked PR, or incomplete checklist prevents automatic closure. A child closed for another reason requires manual evaluation of the epic.

### Checking a historical issue

An upgrade leaves issue history intact. To investigate an older discrepancy, set `repo` to `OWNER/NAME` and `issue` to its number. Run these read-only checks from the plugin checkout.

```bash
gh api "repos/$repo/issues/$issue" --jq '{state, state_reason, labels: [.labels[].name]}'
core/scripts/list-linked-work.sh --repo "$repo" --issue "$issue"
```

| GitHub record | Orchestrator action |
| --- | --- |
| Open with `state:done` | Verify the outcome against the plan, sub-issues and PRs. Keep unfinished work open and use `set-state.sh` to restore its actual stage. For a verified result that needs no PR, post the completion evidence described above and run `complete-issue.sh`. |
| Closed as `completed` with stale labels or an open parent epic | Run `core/scripts/reconcile-issue.sh --repo "$repo" --issue "$issue"`. Check the parent again after resolving any blockers. |
| Closed as `not_planned` or `duplicate` | Preserve the closure reason and review its effect on the parent before closing the epic. |
| Both `human:pending` and `human:decided` | Verify the human response and run `core/scripts/clear-answered-pending.sh --repo "$repo" --issue "$issue"`. It checks the label timeline and keeps a newer pending request. |

A closed issue or an ordinary comment alone cannot resolve a pending decision. Leave an unanswered request with the decider.

## Git hooks in the consumer repo

When `layers.githooks` is on, setup / `bootstrap.sh` installs `.relentless/githooks/pre-commit` and `pre-push`. A fresh bootstrap leaves the layer off. A config with no `layers` key keeps the 1.4.11 hooks. When the layer is on:

- Unset `core.hooksPath` → set it to `.relentless/githooks`. An existing executable `.git/hooks/pre-commit` or `pre-push` is still chained.
- Existing `core.hooksPath` (husky or otherwise) → left unchanged; the hook files gain one `# relentless:githooks` chain call. Re-running does not duplicate it.
- When `layers.githooks` is on, they refuse commits on `main`/`master`, pushes that update `refs/heads/main` or `refs/heads/master`, and non-fast-forward pushes. The pre-push hook sees the old and new SHAs, not the `--force` flag, so a fast-forward update is allowed even if the client passed `--force`. There is no PreToolUse protect-main hook.
- GitHub branch protection on main is **not** enabled by default. Setup asks; pass `--branch-protection` only after an explicit yes (fail-soft). When the githooks layer is on, on Codex without a sandbox those git-side hooks are advisory, since an agent can bypass them with `git push --no-verify` or `git -c core.hooksPath=/dev/null ...`, so branch protection is the only hard lock on `main` there.

## End of turn

There is no Claude Stop hook. The implementer brief is the rule: tests pass, and nothing is left uncommitted, before report back. When `layers.qa` is on, QA checks a turn that slips through. `checks.test` supplies the test command for the merge gate’s local quota fallback.

## Hook regression tests

```bash
bash tests/hooks/test-hooks.sh          # reviewer isolation, decide block; protect-main is gone
bash tests/hooks/test-decide-guard.sh   # agent refusal, forged env, human PTY, UserPromptSubmit, merge ADR guard
bash tests/hooks/test-githooks.sh       # core.hooksPath install, husky chain, main and force-push
python3 tests/agents/test-codex-agent-briefs.py  # Codex TOML instructions cover agents/*.md
```

CI (`.github/workflows/ci.yml`) runs the same scripts. Plugin install, bootstrap, and headless CLI notes: [`setup.md`](setup.md).
