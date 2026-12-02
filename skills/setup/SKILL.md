---
name: setup
description: Prepare a consumer GitHub repo for Relentless — interactive merge/decider/harness, stack detection, bootstrap dry-run then apply, commit seeds on a branch and open a PR (or main for empty repos). Optional first milestone+epic. Use when the user asks to set up Relentless, bootstrap a project, or "prepare the repo".
argument-hint: '[OWNER/NAME] [--workdir PATH]'
allowed-tools: Bash, Read, Grep, Glob, Write, AskUserQuestion
user-invocable: true
---

# /relentless:setup — prepare the user's repo

Goal: the consumer repo works with Relentless end-to-end (labels, real CI, docs blocks, issue forms, config). Prefer this over raw `bootstrap.sh`.

## Interactively collect (AskUserQuestion or chat)

1. **Target** `OWNER/NAME` and local `--workdir` (default `.`)
2. **merge.default**: `auto` | `human`  
   - If stack detection finds no test command, **recommend human** and only set `auto` if the user insists (warn that merge-if-ready trusts CI).
3. **decider.name** (and github login if not `gh api user`)
4. **harness**: `claude` | `codex` | `both`
   Recommended orchestrator model: Codex sol 6.1 or astra; Claude Opus or Fable. This is a recommendation only. Do not pin it in an agent file, and do not warn automatically when another model is selected.
5. **GitHub branch protection on main**: optional question, **off unless the user explicitly says yes**. Do not pass `--branch-protection` otherwise. Git hooks are the `githooks` layer and stay off on a fresh bootstrap. When you ask, state plainly that on Codex without a sandbox the git-side hooks are advisory, since an agent can bypass them with `git push --no-verify` or `git -c core.hooksPath=/dev/null ...`, so branch protection is the only hard lock on `main` there. If they say yes, the apply command includes `--branch-protection` (fail-soft when the token cannot admin the repo). In the same breath, warn that private and organization repositories have GitHub Actions minute limits. When the quota or spending limit is exhausted, the harness runs the configured checks locally on the PR head and notes that on the PR; `merge:auto` may merge and `merge:human` still waits for a person. A self-hosted runner is how to keep real Actions CI. The agent does not merge on local checks when the mode is `merge:human`. If no test command is configured, the run stops at `human:pending`.
6. Optional: **first product outcome** text → after apply, create milestone + epic

## Upgrade (existing Relentless consumer)

If the repo already has Relentless and you only need the new agent briefs / docs blocks:

```bash
"$RELENTLESS_ROOT/core/scripts/bootstrap.sh" --repo OWNER/NAME --workdir . \
  --harness both --upgrade --apply
```

Adds a missing config, the docs block, and missing core labels. Does not edit an existing config, label, template, or workflow. A `.codex` brief is refreshed only when it still has the `relentless:owned` marker. `--upgrade` with harness codex or both removes a legacy `# Relentless Codex pin` from `.codex/config.toml` (the pin comments and the two relentless tables). Then commit on a branch and open a PR as usual.

## Plugin install (before or during)


**Claude (project scope):**
```bash
claude plugin marketplace add marcelusfernandes/relentless
claude plugin install relentless@relentless --scope project -y
```

**Codex 0.165.x (user-level only):**
```bash
codex plugin marketplace add marcelusfernandes/relentless
codex plugin add relentless@relentless
```

Both marketplace adds track the repository default branch (`main`), not a release tag. To hold one release: Claude `claude plugin marketplace add marcelusfernandes/relentless#v2.0.0`; Codex `codex plugin marketplace add marcelusfernandes/relentless --ref v2.0.0`. A full commit SHA as the Claude ref needs Claude Code v2.1.324 or later. Do not write a pin into the consumer `.codex/config.toml`. `--upgrade` removes a legacy project pin from that file.

## Steps

```bash
export RELENTLESS_ROOT=…   # plugin installPath
cd "$WORKDIR"

"$RELENTLESS_ROOT/core/scripts/bootstrap.sh" --check-scopes
# refresh workflow scope if needed:
# gh auth refresh -s workflow

# Dry-run — show plan (stack, CI, docs, labels)
"$RELENTLESS_ROOT/core/scripts/bootstrap.sh" --repo OWNER/NAME --workdir . \
  --merge-default human --decider "NAME" --harness both

# After user approves the plan:
"$RELENTLESS_ROOT/core/scripts/bootstrap.sh" --repo OWNER/NAME --workdir . \
  --merge-default human --decider "NAME" --harness both --apply
# Add --branch-protection only after an explicit yes. Default is off.
```

## Commit + PR

Unless the repo was empty and bootstrap already pushed `main`:

```bash
branch="chore/relentless-setup"
git checkout -b "$branch"
git add AGENTS.md CLAUDE.md .relentless .github docs/relentless .codex 2>/dev/null || true
git status
git commit -m "chore: Relentless setup (config, docs, core labels)"
git push -u origin HEAD
gh pr create --title "chore: Relentless setup" --body "## Relentless setup

- \`.relentless/config.json\` with \`base\`, allowed merge methods, and checks from the repo
- AGENTS.md / CLAUDE.md blocks
- Missing core labels only
"
```

Empty repo: seeds may land on `main` via bootstrap initial commit — still open a follow-up PR if more files need review.

## Optional first wave

If the user described a product outcome:

```bash
"$RELENTLESS_ROOT/core/scripts/create-milestone.sh" --repo OWNER/NAME \
  --title "Theme: subtitle" --outcome "…" --exit-criterion "…"
"$RELENTLESS_ROOT/core/scripts/create-epic.sh" --repo OWNER/NAME \
  --title "… understanding" --milestone "Theme: subtitle" \
  --outcome "…" --exit-criterion "…" --understanding "…"
```

## What "prepared" means

| Artifact | Behavior |
|----------|----------|
| Labels | Create missing core labels only (`state:*`, `human:pending`, `human:decided`, `epic`). Never edit an existing label. |
| Config | New file: `base`, allowed merge methods, `checks.test` from the repo's CI, and `layers.*` all false. An existing config is kept. `checks.test` is filled only when that field is absent or empty. |
| Docs | `<!-- relentless:start -->` blocks upserted from the enabled layers. All layers off ends at `state:review`. |
| Codex guards | With harness `codex` or `both` and `layers.worktrees` or `layers.review` on, bootstrap seeds `.codex/hooks.json` and `.relentless/codex-hook.sh` (both `relentless:owned`, refreshed on upgrade). The printed line is a one-time setup step for you: in the TUI, trust the project and approve each hook once via `/hooks`. `codex exec` sessions started with `--dangerously-bypass-hook-trust` run the hooks regardless of trust. Worktrees need no separate trust; hooks use the primary checkout. A path that is not marked trusted is a setup note in that line. codex-cli 0.165 does not run plugin-bundled hooks; this project file runs the same Bash guards. A native implementer subagent is identified by payload `agent_type`, even when `cwd` is the primary checkout. A separate `codex exec` implementer has no `agent_type` and relies on inherited `RELENTLESS_ROLE`. |
| Layers | A fresh bootstrap leaves every layer off. No `layers` key keeps the 1.4.11 layers on, including githooks. A marked `.codex` brief or `.relentless/layers` file is refreshed; a file without the marker is not touched. `merge:auto` does nothing while `layers.merge` is off. |
| Branch protection | **Off** unless the setup question was answered yes (`--branch-protection`, fail-soft). On Codex without a sandbox the git hooks are advisory (`git push --no-verify` or `git -c core.hooksPath=/dev/null ...`); branch protection is the only hard lock on `main` there. Private and organization repos have Actions minute limits; when they are exhausted, `merge-if-ready` falls back to local checks and notes it on the PR. A self-hosted runner keeps real CI. `merge:human` still waits. |

Never vendor plugin `agents/` / `skills/` into the consumer.


## After setup — product loop is self-sufficient

Once the user describes the product, the **orchestrator** (not a human driver) must:
1. Create milestone + epic + sub-issues
2. Implement → `state:review`. With every layer off (a fresh bootstrap), stop there. The human merges, and the issue moves to `state:done` once the PR is merged.
3. When `layers.qa`, `layers.review`, and `layers.merge` are on: QA, then spawn the isolated reviewer (`run-isolated-review.sh --also-merge` or equivalent nested `claude`/`codex`), then `merge-if-ready`, without waiting for a resume prompt.

Dogfood / real-user simulation: install plugin → `/relentless:setup` → answer questions → ask for the product. With the layers off, nobody wires review or merge in the middle of the wave. The human merges at `state:review`.
