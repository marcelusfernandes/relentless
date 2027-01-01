# Relentless

Reusable **agent workflow plugin** for [Claude Code](https://docs.anthropic.com/en/docs/claude-code) and [Codex CLI](https://github.com/openai/codex) (verified against **codex-cli 0.165.x**): GitHub issues and milestones as product outcomes, human decision gates, and a configurable merge policy. Isolated review and agent auto-merge run only when those layers are on. A fresh bootstrap leaves every layer off, so the wave stops at `state:review` and a human merges.

Install the plugin and set up the repo to run the agent workflow. The local board works without repo setup.

## Local issue board

Open the board in your project with **`/relentless:board`** in Claude Code, or ask Codex to open the local board with the Relentless **`board`** skill. From your project checkout, the same launcher works in either harness:

```bash
"$RELENTLESS_ROOT/core/scripts/board.sh"
```

The launcher detects a GitHub `origin` in your Git checkout and opens the board at `http://127.0.0.1:4782/` when the port is free. Repeat `--repo OWNER/REPO` to list multiple projects. Use `--demo` to try the board without GitHub, `--no-browser` to print the URL without opening it, or `--port 4783` to choose another port. The board requires Python 3.9+ and a modern browser. Live repositories require an authenticated `gh` with access to those repositories and support for `gh api --paginate --slurp`.

Open the board **from the project checkout** to comment and confirm decisions with your `gh` account. No bootstrap, bot or Cloud connection is required. The local board enables writes only for the matching GitHub `origin`. Use `--read-only` to disable them. Other repositories in the picker remain read-only. The existing `--cloud-decisions` mode is separate.

- **Comment** posts discussion and leaves all labels alone.
- **Decisions** lets the human review a choice or write a response, even if the pending issue has no request comment. The configured `decider.github` must have label permissions. Without a config file, only the owner or a repository admin may decide. Confirmation records the answer, exchanges `human:pending` for `human:decided` and returns the open issue to `state:todo`. It does not approve a PR or ADR.
- **Chat notice** is delivered on the next prompt or Bash tool completion in a compatible session for the same repository when plugin hooks are enabled and trusted. It links to the comment and never starts a turn on its own.

[Board guide](core/board/README.md)

## Getting started

Zero → first product request. Use Claude Code **or** Codex CLI (or both). Commands below match the scripts and CLIs in this repo (Claude Code 2.1.x / codex-cli 0.165.x).

### 1. Prerequisites

Install and confirm on your PATH:

| Tool | Why |
|------|-----|
| **git** | Clone, worktrees, PRs |
| **GitHub CLI (`gh`)** | Issues, labels, PRs, scopes |
| **jq** | Config / JSON in `core/scripts` |
| **python3** | Review bundles, decision helpers and tests |
| **Claude Code** and/or **Codex CLI** | Harness that loads the plugin |

```bash
gh auth login
gh auth refresh -s workflow   # needed when the ci layer seeds .github/workflows
```

The GitHub login stays in `gh` (agents reuse that account). Confirm the workflow scope:

```bash
# After you set RELENTLESS_ROOT (step 2):
"$RELENTLESS_ROOT"/core/scripts/bootstrap.sh --check-scopes
```

### 2. Install the plugin

**Claude Code** (prefer **project** scope so `.claude/settings.json` records the plugin):

```bash
claude plugin marketplace add marcelusfernandes/relentless
claude plugin install relentless@relentless --scope project -y
```

Find the install path and export it:

```bash
claude plugin list --json   # → installPath for relentless
export RELENTLESS_ROOT="<installPath>"
# example: ~/.claude/plugins/cache/relentless/relentless/<version>
```

**Codex CLI** (user-level only — no project-scope flag on 0.165.x; each collaborator installs):

```bash
codex plugin marketplace add marcelusfernandes/relentless
codex plugin add relentless@relentless
```

Cache path is **per version**. Pick the version directory and export it:

```bash
ls ~/.codex/plugins/cache/relentless/relentless/
export RELENTLESS_ROOT=~/.codex/plugins/cache/relentless/relentless/<version>   # use the version you installed
```

Codex (0.165) does not run plugin-bundled hooks. Bootstrap creates the `reviewer`, `qa`, and `documenter` briefs in `.codex/agents/*.toml` only while the matching layer is on (`layers.review`, `layers.qa`, `layers.docs`), and refreshes an existing brief that still has the `relentless:owned` marker. It does not create the orchestrator, implementer, or planner briefs. When `layers.worktrees` or `layers.review` is on, it seeds `.codex/hooks.json`. One-time setup in the Codex TUI, after bootstrap and before the first run: trust the repo folder (Codex loads the project's `.codex/agents/` and hooks only for a trusted project) and, when hooks were seeded, approve each hook once via `/hooks`. `codex exec` sessions started with `--dangerously-bypass-hook-trust` run the hooks regardless of trust. Worktrees need no separate trust.

Keep `RELENTLESS_ROOT` in your shell profile if you run scripts outside the agent.

### 3. Set up your consumer repo

In the **target product repo** (not this plugin repo):

- **Claude:** run **`/relentless:setup`**
- **Codex:** invoke skill **`setup`** (ask the agent to run the Relentless `setup` skill)

Setup asks:

1. Target `OWNER/NAME` and local workdir (default `.`)
2. **merge.default** — `auto` or `human` (recommends `human` if no test command)
3. **decider name** (and GitHub login if not `gh api user`)
4. **harness** — `claude` | `codex` | `both`
5. **Branch protection on main?** — **off** unless you explicitly say yes. Git hooks are the `githooks` layer and stay off on a fresh bootstrap. When that layer is on, on Codex without a sandbox those hooks are advisory (`git push --no-verify` or `git -c core.hooksPath=/dev/null ...`); branch protection is the only hard lock on `main` there.
6. Optional first product outcome → milestone + epic after apply

Setup dry-runs, then applies, commits seeds on **`chore/relentless-setup`**, and opens a PR. **Merge that PR** to bring the setup files into the base branch. Bootstrap creates GitHub labels during apply.

Or run the scripts yourself (same flags as the skill):

```bash
gh auth refresh -s workflow
"$RELENTLESS_ROOT"/core/scripts/bootstrap.sh --check-scopes
"$RELENTLESS_ROOT"/core/scripts/bootstrap.sh --repo OWNER/NAME --workdir /path/to/checkout \
  --merge-default human --decider YourName --harness both
# review plan, then:
"$RELENTLESS_ROOT"/core/scripts/bootstrap.sh --repo OWNER/NAME --workdir /path/to/checkout \
  --merge-default human --decider YourName --harness both --apply
# Add --branch-protection only after an explicit yes.
```

What bootstrap seeds: see [Prepare a consumer repo](#prepare-a-consumer-repo-required). On a fresh bootstrap the ci, githooks, and templates layers are off, so those files are not seeded until you turn the layer on.

### Upgrade an existing consumer (1.4.9+)

[Update the plugin](#update-to-250) first and point `RELENTLESS_ROOT` at the updated install. Run the setup upgrade below to refresh a previously bootstrapped project's Relentless-managed files.

Plain `--apply` skips a file that already exists, except one that still carries the `relentless:owned` marker: that file is refreshed. `--upgrade` does the same refresh, and it also removes a legacy Codex marketplace pin (see [Marketplace and versions](#marketplace-and-versions)).

```bash
"$RELENTLESS_ROOT"/core/scripts/bootstrap.sh --repo OWNER/NAME --workdir . \
  --harness both --upgrade --apply
```

`--upgrade` preserves existing settings and fills `checks.test` when it is missing or empty and can be detected. It leaves existing labels, templates, and workflows in place. A `.codex` brief (`.codex/agents/*.toml`) that still carries the `relentless:owned` marker is refreshed. That is how new orchestrator rules reach consumers. A brief without the marker is left as the repo wrote it. It still adds a missing config, the docs block, and missing core labels.

### 4. First product request

In the consumer repo (with the setup PR merged), tell the agent the **product outcome** you want — e.g. “Ship a CLI that does X; exit when Y.”

What happens next:

1. Milestone + understanding epic, then sub-issues.
2. An implementer branch and a PR. A separate worktree is used only when `layers.worktrees` is on.
3. The wave stops at `state:review`. A human merges, and the orchestrator reconciles the issue to `state:done` once GitHub shows it closed as completed. A fresh bootstrap leaves every layer off, so this is the whole loop. A new config's `merge.default` is `human` unless you set `auto`, and `merge:auto` still does nothing while `layers.merge` is off.

For an unambiguous resolution without code, the orchestrator posts the verified outcome and evidence with `core/scripts/comment-agent.sh --repo OWNER/NAME --issue N --body-file PATH`. On an open issue the supplied body starts with `<!-- relentless:completion -->` on its own line, followed by the substantive result. Use a trusted repository identity and post after the latest plan or decision. Then run `core/scripts/complete-issue.sh --repo OWNER/NAME --issue N`. The helper verifies GitHub closure as completed with `state:done` and can finish an open issue already labeled `state:done`. Pending decisions and active linked work block this route. A label-only change to `state:done` through `set-state.sh` requires an issue already closed as completed.

After an external merge closes an issue, or a person closes it as completed, run `core/scripts/reconcile-issue.sh --repo OWNER/NAME --issue N`. It repairs stale or missing state labels and reevaluates the native epic parent. It preserves workflow decisions, review labels, and other closure reasons. The orchestrator checks recent closures in the managed repository after the last successful synchronization. See [closure discovery and checkpoints](docs/harness-profiles.md#reconciling-external-closures).

`core/scripts/close-epic.sh --repo OWNER/NAME --epic N` verifies that every native child in the same repository is closed as completed. Pending decisions, blocking or conflicting review state, active linked pull requests, and incomplete checklists prevent automatic closure. A child closed as `not_planned` or `duplicate` requires manual evaluation of the epic.

Optional layers run only when that switch is true. Each layer's text is `agents/layers/<layer>.md` (copied to `.relentless/layers/` while the layer is on):

- `layers.qa` — QA before review
- `layers.review` — isolated reviewer, then a verdict. Entering `state:review` requires an open PR that closes the issue. When QA is enabled, review requires a passing QA section. Approval requires recorded passing tests on the PR head and a diff that preserves how the tests run.
- `layers.merge` — `merge-if-ready`, and only together with `layers.review`. With `merge:auto` and a green reviewed head SHA the agent may merge, pinned with `--match-head-commit`, and it will not merge while `human:pending` is open. A behind or conflicting branch is updated by merging the base into it (never rebase, never force-push), with up to two attempts. After each successful update, QA (when enabled) and review run again on the new head. With `merge:human` it posts ready-to-merge and waits.

You step in for **human gates**. The orchestrator posts the question on the issue (`human:pending` and `state:blocked`) and moves on. It does not end the turn with that question only in chat.

- **Claude:** the human types `/relentless:decide <issue> <option>` in the session (UserPromptSubmit hook records it), or confirms on the local board. The option number alone is not recorded.
- **Codex:** the human confirms on the local board, outside the agent session. A plain comment on the issue leaves `human:pending` in place.

Headless Claude (`claude -p`): set `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0` so print mode does not kill long background waits — details in [`docs/harness-profiles.md`](docs/harness-profiles.md).

### 5. Updating the plugin

**Claude:**

```bash
claude plugin marketplace update relentless
claude plugin update relentless@relentless -y
# restart Claude Code to apply
```

**Codex** (no `plugin update` subcommand on 0.165.x — refresh marketplace, then re-add):

```bash
codex plugin marketplace upgrade relentless
codex plugin remove relentless@relentless
codex plugin add relentless@relentless
ls ~/.codex/plugins/cache/relentless/relentless/   # point RELENTLESS_ROOT at the new version
```

### Marketplace and versions

The marketplace catalogs do not follow a tag. Each plugin entry points at this repo with a relative source and no git ref:

| Catalog | Source in the manifest |
|---------|------------------------|
| `.agents/plugins/marketplace.json` (Codex) | `{ "source": "local", "path": "./" }` |
| `.claude-plugin/marketplace.json` (Claude Code) | `"./"` |
| `marketplace/marketplace.json` | `"./"` |

`.codex-plugin/plugin.json` is the plugin manifest (version, skills, hooks, agents). It has no marketplace ref. The `version` field in these files is the label on that commit. It does not select a tag.

An add or update with no ref follows the repository's default branch. For this repo that branch is `main`, so unpinned installs and updates follow `main`. Claude Code documents this: `owner/repo` with no `#ref` clones the default branch, and `claude plugin marketplace update` refreshes that ref (the default branch, when you did not pin one). Codex documents `marketplaces.<name>.ref` as optional; with it unset, the marketplace is not pinned to a tag.

The Codex `--ref` pin was tested with codex-cli 0.165.0: in an isolated `CODEX_HOME`, `codex plugin marketplace add marcelusfernandes/relentless --ref v2.0.0` wrote `ref = "v2.0.0"` under `[marketplaces.relentless]` and fetched commit `dd05dc2` (version 2.0.0). The Claude Code `#ref` pin comes from Claude Code's marketplace docs and was not tested against this repo.

**Claude Code.** Pin the marketplace to a branch, tag, or commit when you add it. A tag pin:

```bash
claude plugin marketplace add marcelusfernandes/relentless#v2.5.0
```

`owner/repo@ref` is the same pin. `claude plugin marketplace update` then refreshes that ref (the latest commit of the branch or tag), not `main`. Pinning with a full 40-character commit SHA needs Claude Code v2.1.324 or later. Because the plugin source inside the catalog is `./`, the pin is the marketplace checkout. There is no second pin on the plugin entry.

**Codex CLI (0.165).** Pin on add. `codex plugin marketplace add --help` on codex-cli 0.165.0 describes `<SOURCE>` as a local path, `owner/repo[@ref]`, an HTTPS Git URL, or an SSH Git URL, and `--ref <REF>` as the Git ref to fetch:

```bash
codex plugin marketplace add marcelusfernandes/relentless --ref v2.5.0
```

`marcelusfernandes/relentless@v2.5.0` is the same pin. The config equivalent is `marketplaces.<name>.ref` (a branch, tag, or commit) in `~/.codex/config.toml`, or in a trusted project's `.codex/config.toml` (Codex loads project config only for a trusted project):

```toml
[marketplaces.relentless]
source_type = "git"
source = "https://github.com/marcelusfernandes/relentless"
ref = "v2.5.0"
```

That is not the pin v1.4.11 wrote for you. That release appended a block to the consumer project's `.codex/config.toml`, marked `# Relentless Codex pin`, with `ref = "v1.4.11"` and a `[plugins."relentless@relentless"]` table. Codex reinstalls that ref into the shared plugin cache, so `bootstrap --upgrade` (harness `codex` or `both`) removes the marker comment, the companion comment, and those two tables. A pin you write yourself, without the `# Relentless Codex pin` comment, is left in place. `--upgrade` only edits `.codex/config.toml` in the consumer workdir, so a pin in `~/.codex/config.toml` is not removed. A pin you set with `--ref` or `@ref` does not use that comment, so `--upgrade` leaves it alone.

### Update to 2.5.0

These instructions cover Codex CLI 0.173 and Claude Code 2.1.x.

**Codex CLI.** For an unpinned install, refresh the marketplace and check the version:

```bash
codex plugin marketplace upgrade relentless
codex plugin list --marketplace relentless --json
```

For a manual pin, edit `ref = "v2.5.0"` under `[marketplaces.relentless]` in the config where you set the pin, then run the same commands.

**Claude Code.** For an unpinned install, refresh the marketplace and update the installed plugin:

```bash
claude plugin marketplace update relentless
claude plugin update relentless@relentless --scope user
```

Use `--scope project` or `--scope local` if that is where you installed the plugin. For a manual pin, edit `extraKnownMarketplaces.relentless.source.ref` to `v2.5.0` in the settings for the marketplace's scope, then synchronize that catalog with `claude plugin marketplace add marcelusfernandes/relentless#v2.5.0` in the same scope. Run the plugin update in the plugin's install scope. Restart Claude Code and check the install path with `claude plugin list --json`.

For both harnesses, check that `RELENTLESS_ROOT` points to the updated install. Run `"$RELENTLESS_ROOT/core/scripts/board.sh" --demo` as a smoke test. For an already bootstrapped project, see [Upgrade an existing consumer](#upgrade-an-existing-consumer-149).

### 6. Troubleshooting

- **An open issue shows `state:done`** — check the outcome and linked work before closing it. Keep unfinished work open. For a verified result that needs no further PR, use the [completion and reconciliation guide](docs/harness-profiles.md#checking-a-historical-issue).
- **The agent will not record a human answer** — expected. The human types `/relentless:decide <issue> <option>` in Claude Code or confirms on the local board (Codex has no TTY). A plain comment on the issue leaves `human:pending` in place.
- **CI fails with “unknown stack” / no test** — when `layers.ci` is on and no test command is detected, bootstrap writes a fail-closed `relentless-ci.yml`. Edit that workflow to run real checks. Bootstrap does not generate it from `.relentless/config.json` and skips the file once it exists.
- **Stale Codex scripts** — cache is per version; `ls ~/.codex/plugins/cache/relentless/relentless/` and update `RELENTLESS_ROOT`.
- **Missing `workflow` scope** — `gh auth refresh -s workflow`, then `bootstrap.sh --check-scopes`.
- **Headless Claude stops mid-wave** — set `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0` (see harness profiles).

---

## Prepare a consumer repo (required)

For the agent workflow, use **Getting started → Set up** (`/relentless:setup` or skill `setup`). Low-level: `"$RELENTLESS_ROOT"/core/scripts/bootstrap.sh` (see above).

### What setup / bootstrap does

| Piece | Behavior |
|-------|----------|
| **Config** | Writes `.relentless/config.json` when it is missing: `base`, the merge methods the repo allows, `checks.test` from the repo's own workflow, and `layers.*` all false. An existing config is kept. `checks.test` is filled from the repo workflow only when that field is absent or empty. |
| **AGENTS.md / CLAUDE.md** | Upserts a `<!-- relentless:start -->` … `<!-- relentless:end -->` block. The wave ends at `state:review`. Each enabled layer adds one line. The checks table shows the config's commands. |
| **Labels** | Creates missing core labels only (`state:*`, `human:pending`, `human:decided`, `epic`). Never edits an existing label. |
| **Layers** | A fresh bootstrap leaves every layer off. A config with no `layers` key keeps the 1.4.11 layers on, including githooks. Inside `layers`, a switch runs only when it is true. Enabled layer files are copied from `agents/layers/<layer>.md` to `.relentless/layers/`. A file that still has the `relentless:owned` marker is refreshed; a file without it is left as the repo wrote it. `merge:auto` has no effect while `layers.merge` is off: `merge-if-ready` exits with `merge layer is off; merge:auto has no effect` and does not merge. |
| **Branch protection** | **Off** unless you pass `--branch-protection` after an explicit yes in setup. Fail-soft if the token cannot admin the repo. When the githooks layer is on, on Codex without a sandbox those git hooks are advisory (`git push --no-verify` or `git -c core.hooksPath=/dev/null ...`); branch protection is the only hard lock on `main` there. |
| **Actions minutes** | After approval on the current head, `merge-if-ready` can fall back to local checks if Actions reports quota exhaustion. A passing run can satisfy the merge check for `merge:auto`. `merge:human` still waits for a person. If quota exhaustion also prevents recording passing tests for review, the flow stops at the approval gate before the fallback. If the fallback runs and finds no local test command, it requests a decision. |

Setup then commits seeds on `chore/relentless-setup` and opens a PR (empty repos may seed `main` first). **Merge that PR.**

### Human decisions

Agents use the same GitHub account as the decider, so they must not record decisions themselves.

- New ADRs stay **proposed** until the human decides. `/relentless:decide <issue> <option> --adr <path>` in Claude Code records the decision and accepts the ADR. After the plain command or a decision on the local board, the ADR stays proposed until the orchestrator marks it accepted. Among the agents only the orchestrator does that, only with the human's recorded decision and the `human:decided` label on the issue, and it copies what the human decided without adding to it. The orchestrator posts the options and recommendation and marks the issue `human:pending` and `state:blocked`. Only the human or the hook relaying the human’s answer records the decision.
- **Claude:** the UserPromptSubmit hook records the decision when the human types `/relentless:decide <issue> <option>`. Other typed answers are not recorded.
- **Codex:** commands have no TTY, even in the interactive TUI. The human confirms on the local board, outside the agent session.
- If anything stops the orchestrator, including a rule in the repo's own docs and before any issue exists, it asks on GitHub (`human:pending` plus `state:blocked`) and does not end the turn with the question only in chat.
- If an issue is `human:pending`, the orchestrator has already posted the options. Move on to another ready issue. Do not retry.

### Review large generated files

The review bundle skips lockfiles and summarizes files marked as generated. For example, add this rule to the repository’s `.gitattributes` on the base branch before reviewing a change to the compiled JavaScript.

```gitattributes
dist/** linguist-generated=true
```

Run the helper from the consumer checkout, or pass its path with `--workdir`.

```bash
"$RELENTLESS_ROOT"/core/scripts/build-review-bundle.sh --repo OWNER/NAME \
  --pr 42 --issue 41 --workdir . --out /tmp/review-bundle.md
```

A line such as `skipped (generated): dist/app.js, +30188 -1 lines` replaces the patch. Include a regeneration check in the PR’s QA section so the reviewer can verify the output. The helper reads attributes from the PR’s base commit, keeping new rules in the PR from hiding changes. It shows the full patch for a rename between generated and handwritten code.

If the base commit is unavailable locally, the helper warns and keeps generated diffs. Fetch the base branch and rebuild the bundle to apply the filter. A failed diff download stops the review.

### Hook tests

```bash
bash tests/hooks/test-hooks.sh
bash tests/hooks/test-decide-guard.sh
bash tests/hooks/test-githooks.sh
python3 tests/agents/test-codex-agent-briefs.py
```

CI runs the same scripts (`.github/workflows/ci.yml`). Codex (0.165) does not run plugin-bundled hooks. Bootstrap creates the `reviewer`, `qa`, and `documenter` briefs in `.codex/agents/*.toml` only while the matching layer is on (`layers.review`, `layers.qa`, `layers.docs`), and refreshes an existing brief that still has the `relentless:owned` marker. It does not create the orchestrator, implementer, or planner briefs. When `layers.worktrees` or `layers.review` is on, it seeds `.codex/hooks.json`. Before the first run, trust the repo folder, and when hooks were seeded approve each hook once via `/hooks` (see [Install the plugin](#2-install-the-plugin)). The Python check fails if a TOML drops a normative rule from its brief.

## After setup

Ask the agent for a product outcome (see [Getting started → First product request](#4-first-product-request)). Manual script equivalents if you need them:

```bash
"$RELENTLESS_ROOT"/core/scripts/create-milestone.sh --repo OWNER/NAME --title "Theme: subtitle" \
  --outcome "…" --exit-criterion "…"
"$RELENTLESS_ROOT"/core/scripts/create-epic.sh --repo OWNER/NAME --title "… understanding" \
  --milestone "Theme: subtitle" --outcome "…" --exit-criterion "…"
"$RELENTLESS_ROOT"/core/scripts/create-issue.sh --repo OWNER/NAME --title "feat: …" \
  --milestone "Theme: subtitle" --type enhancement --parent N --label merge:auto
```

Implement → **stop at `state:review`**. QA, review, and merge run only when those layers are on. A `merge:auto` label does nothing while `layers.merge` is off.

After `human:decided`, use the verified decision for the current request. A subsequent board comment marked `relentless:discussion` is only context. For legacy replies, use the latest applicable human comment. If `human:pending` remains, the orchestrator runs `clear-answered-pending.sh`, which checks the label history before removing it. Run `list-linked-work.sh` before creating sub-issues or PRs to see existing work and the checklist saved by `record-plan.sh`.

`create-milestone.sh` reuses an exact title. With an existing goal issue, pass `--goal N` to `create-epic.sh` to create or reuse the linked epic. `create-issue.sh --parent` reuses a matching `--key` (the title slug by default) under the parent or a sibling epic of the same goal. `open-pr.sh` reuses an open PR for the head branch or issue. A new PR gets `Closes #N` when the issue comes from `--issue N` or the branch name `<type>/<n>-<slug>`.

Setup, install, and CLI notes: **`docs/setup.md`**. Harness profiles: **`docs/harness-profiles.md`**. Plan / backlog: **`docs/PLAN.md`**.

## Layout

```
.agents/plugins/marketplace.json   Codex marketplace catalog
.claude-plugin/                    Claude manifests
.codex-plugin/ + plugin.json       Codex / Agent Plugins manifests
.codex/agents/                     Codex agent stubs (plugin; optional consumer seed)
agents/ skills/ commands/ hooks/   Runtime surfaces (plugin only — do not vendor)
agents/layers/                     Layer text, copied when that layer is on
core/                              labels, templates, scripts, schemas
AGENTS.md                          Doctrine (Claude + Codex)
docs/                              setup, harness profiles, deferred, PLAN
```

## License

MIT

## Decision records & worktrees

- When `layers.decisions` is on, durable choices live in `docs/decisions/` (ADR = human gate via `/decide`; notes = no gate). Agents read them before plan/implement. A fresh bootstrap leaves that layer off.
- When `layers.worktrees` is on, each implementer works in its own git worktree (`skills/worktree-segura`, `worktree-create.sh`) on `<type>/<n>-<slug>` from the repo base branch (`base` in `.relentless/config.json`). A fresh bootstrap leaves that layer off.
