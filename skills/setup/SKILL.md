---
name: setup
description: Prepare a consumer GitHub repo for Relentless — interactive merge/decider/harness, stack detection, bootstrap dry-run then apply, commit seeds on a branch and open a PR (or main for empty repos). Optional first milestone+epic. Use when the user asks to set up Relentless, bootstrap a project, or "prepare the repo".
argument-hint: '[OWNER/NAME] [--workdir PATH]'
allowed-tools: Bash, Read, Grep, Glob, Write, AskUserQuestion
user-invocable: true
---

# /relentless:setup — prepare the user's repo

Setup prepares the consumer’s config, workflow instructions, and core labels. CI and issue forms are enabled through the `ci` and `templates` layers. The local issue board works without setup. For board requests, use the Relentless `board` skill.

## Interactively collect (AskUserQuestion or chat)

1. **Target** `OWNER/NAME` and local `--workdir` (default `.`)
2. **merge.default**: `auto` | `human`  
   - If stack detection finds no test command, **recommend human** and only set `auto` if the user insists (approval requires passing test evidence on the PR head).
3. **decider.name** (and github login if not `gh api user`)
4. **harness**: `claude` | `codex` | `both`
   Recommended orchestrator model: Codex sol 6.1 or astra; Claude Opus or Fable. This is a recommendation only. Do not pin it in an agent file, and do not warn automatically when another model is selected.
5. **GitHub branch protection on main**: optional question, **off unless the user explicitly says yes**. Do not pass `--branch-protection` otherwise. Git hooks are the `githooks` layer and stay off on a fresh bootstrap. When you ask, state plainly that on Codex without a sandbox the git-side hooks are advisory, since an agent can bypass them with `git push --no-verify` or `git -c core.hooksPath=/dev/null ...`, so branch protection is the only hard lock on `main` there. If they say yes, the apply command includes `--branch-protection` (fail-soft when the token cannot admin the repo). Explain that private and organization repositories can exhaust Actions minutes. The merge gate then runs local checks only if the current head already has approval. If quota exhaustion prevents recording passing tests for review, the flow stops at the approval gate.
6. Optional: **first product outcome** text → after apply, create milestone + epic

## Upgrade (existing Relentless consumer)

If the repo already has Relentless, update the plugin first and verify that `RELENTLESS_ROOT` points to the updated installation. Refresh the consumer's plugin-managed files with:

```bash
"$RELENTLESS_ROOT/core/scripts/bootstrap.sh" --repo OWNER/NAME --workdir . \
  --harness both --upgrade --apply
```

Adds a missing config, the docs block, and missing core labels. Preserves existing settings, with one exception for a missing or empty `checks.test` when bootstrap detects a command. Leaves existing labels, templates, and workflows in place. A `.codex` brief is refreshed only when it still has the `relentless:owned` marker. That refresh is how new orchestrator rules reach consumers. `--upgrade` with harness codex or both removes a legacy `# Relentless Codex pin` from `.codex/config.toml` (the pin comments and the two relentless tables). Then commit on a branch and open a PR as usual.

## Plugin install (before or during)


**Claude (project scope):**
```bash
claude plugin marketplace add marcelusfernandes/relentless
claude plugin install relentless@relentless --scope project -y
```

An unpinned Claude marketplace add follows this repo's default branch (`main`), not a tag. Pin with `marcelusfernandes/relentless#<ref>` (`owner/repo@ref` is the same). A full 40-character commit SHA needs Claude Code v2.1.324 or later. `marketplace update` refreshes the ref you added, not `main`. The Claude Code `#ref` pin comes from Claude Code's marketplace docs and was not tested against this repo.

**Codex 0.165.x (user-level only):**
```bash
codex plugin marketplace add marcelusfernandes/relentless
codex plugin add relentless@relentless
```

Codex (0.165) does not run plugin-bundled hooks. Bootstrap copies the briefs to `.codex/agents/*.toml` and, when `layers.worktrees` or `layers.review` is on, seeds `.codex/hooks.json`. One-time setup in the Codex TUI, after bootstrap and before the first run: trust the repo folder (Codex loads the project's `.codex/agents/` and hooks only for a trusted project) and, when hooks were seeded, approve each hook once via `/hooks`. `codex exec` sessions started with `--dangerously-bypass-hook-trust` run the hooks regardless of trust. Worktrees need no separate trust.

An unpinned Codex marketplace add follows this repo's default branch (`main`), not a tag. Pin with `codex plugin marketplace add marcelusfernandes/relentless --ref v2.4.0` or `marcelusfernandes/relentless@v2.4.0` (`codex plugin marketplace add --help` on codex-cli 0.165.0 lists both). The Codex `--ref` pin was tested with codex-cli 0.165.0: in an isolated `CODEX_HOME`, `codex plugin marketplace add marcelusfernandes/relentless --ref v2.0.0` wrote `ref = "v2.0.0"` under `[marketplaces.relentless]` and fetched commit `dd05dc2` (version 2.0.0). The config equivalent is `marketplaces.<name>.ref` in `~/.codex/config.toml`, or in a trusted project's `.codex/config.toml`. v1.4.11 wrote a project `.codex/config.toml` block marked `# Relentless Codex pin` with `ref = "v1.4.11"`. `bootstrap --upgrade` removes that marker and the two relentless tables, because Codex would keep reinstalling that ref. A pin you write without that comment, including one set with `--ref` or `@ref`, is left in place. Details are in the README section "Marketplace and versions".

### Update to 2.4.0

- **Codex CLI 0.173.** Run `codex plugin marketplace upgrade relentless` and verify with `codex plugin list --marketplace relentless --json`. For a manual pin, first set `ref = "v2.4.0"` under `[marketplaces.relentless]` in the applicable config.
- **Claude Code 2.1.356.** For an unpinned install, run `claude plugin marketplace update relentless`. For a manual pin, set `extraKnownMarketplaces.relentless.source.ref` to `v2.4.0` and synchronize the catalog with `claude plugin marketplace add marcelusfernandes/relentless#v2.4.0` in the catalog's scope. Then run `claude plugin update relentless@relentless --scope user`, using `project` or `local` in place of `user` as appropriate. Restart Claude Code and check the path in `claude plugin list --json`.

Set `RELENTLESS_ROOT` to the new install before running the setup upgrade. To verify the board separately, run `"$RELENTLESS_ROOT/core/scripts/board.sh" --demo`. The demo needs Python 3.9+ and a modern browser.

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

Unless the repo was empty and bootstrap already pushed `main`, create the setup branch and commit. The example assumes a clean checkout before bootstrap. Check `git status --short` before applying the plan. In a checkout with existing changes, stage only the setup changes and preserve unrelated work. Include any additional files created by enabled layers individually after reviewing the bootstrap output.

```bash
branch="chore/relentless-setup"
git checkout -b "$branch"
for setup_file in AGENTS.md CLAUDE.md .relentless/config.json \
  .codex/agents/{orchestrator,planner,implementer,reviewer,qa,documenter}.toml; do
  [[ -f "$setup_file" ]] || continue
  git add -- "$setup_file"
done
git status --short
git diff --cached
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
| Codex guards | With harness `codex` or `both` and `layers.worktrees` or `layers.review` on, bootstrap seeds `.codex/hooks.json` and `.relentless/codex-hook.sh` (both `relentless:owned`, refreshed on upgrade). One-time setup in the Codex TUI, after bootstrap and before the first run: trust the repo folder (Codex loads the project's `.codex/agents/` and hooks only for a trusted project) and, when hooks were seeded, approve each hook once via `/hooks`. `codex exec` sessions started with `--dangerously-bypass-hook-trust` run the hooks regardless of trust. Worktrees need no separate trust; hooks use the primary checkout. A path that is not marked trusted is a setup note in that line. codex-cli 0.165 does not run plugin-bundled hooks; this project file runs the same Bash guards. A native implementer subagent is identified by payload `agent_type`, even when `cwd` is the primary checkout. A separate `codex exec` implementer has no `agent_type` and relies on inherited `RELENTLESS_ROLE`. |
| Layers | A fresh bootstrap leaves every layer off. No `layers` key keeps the 1.4.11 layers on, including githooks. A marked `.codex` brief or `.relentless/layers` file is refreshed; a file without the marker is not touched. `merge:auto` does nothing while `layers.merge` is off. |
| Branch protection | **Off** unless the setup question was answered yes (`--branch-protection`, fail-soft). On Codex without a sandbox the git hooks are advisory (`git push --no-verify` or `git -c core.hooksPath=/dev/null ...`); branch protection is the only hard lock on `main` there. |

Never vendor plugin `agents/` / `skills/` into the consumer.


## After setup — product loop

Once the user describes the product, the orchestrator:
1. Creates a milestone, an understanding epic, and sub-issues.
2. Dispatches an implementer. The wave stops at `state:review`. A human merges. A fresh bootstrap leaves every layer off, so that is the whole loop. `merge:auto` does nothing while `layers.merge` is off.
3. Runs a layer only when that `layers.*` switch is true. Text for each layer is `agents/layers/<layer>.md`. QA, an isolated reviewer (`run-isolated-review.sh`), and `merge-if-ready` are those optional layers. `layers.merge` works only with `layers.review` also on.

If anything stops the orchestrator, including before any issue exists, it asks on GitHub (`human:pending` and `state:blocked`) and does not end the turn with the question only in chat.

Dogfood: install the plugin, run `/relentless:setup`, answer the questions, and ask for the product. Do not wire review or merge by hand while those layers are on; with them off, a human merges at state:review.
