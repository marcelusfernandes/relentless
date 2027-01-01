# Setup, install, and CLI notes

Load this file when installing Relentless, bootstrapping or upgrading a consumer repo, or spawning a headless Claude/Codex session. Day-to-day doctrine stays in [`AGENTS.md`](../AGENTS.md). Harness spawn profiles stay in [`harness-profiles.md`](harness-profiles.md). Human getting-started steps stay in the [README](../README.md).

## Setup / Bootstrap

Prefer skill **`setup`** / `/relentless:setup` (interactive → dry-run → apply → PR). Low-level:

```bash
core/scripts/bootstrap.sh --check-scopes
core/scripts/bootstrap.sh --repo OWNER/NAME --workdir PATH \
  --merge-default human --decider Marcelus --harness both          # dry-run
core/scripts/bootstrap.sh --repo OWNER/NAME --workdir PATH \
  --merge-default human --decider Marcelus --harness claude --apply
```

Bootstrap adds a missing `.relentless/config.json` (repo `base`, allowed merge methods, checks, and every layer false), the docs block, and missing core labels. It fills `checks.test` only when that field is absent or empty. A config with no `layers` key keeps the 1.4.11 layers on, including githooks. A `.codex` brief or `.relentless/layers` file is refreshed only while it still has the `relentless:owned` marker. **Never** vendor plugin `agents/`/`skills/`.

Upgrade an existing consumer after updating the plugin:

```bash
"$RELENTLESS_ROOT/core/scripts/bootstrap.sh" --repo OWNER/NAME --workdir . \
  --harness both --upgrade --apply
```

`--upgrade` preserves existing settings, with one exception for a missing or empty `checks.test` when bootstrap detects a command. It leaves existing labels, templates, and workflows in place. A `.codex` brief is refreshed only when it still has the `relentless:owned` marker.

## Plugin install (do not copy agents/skills)

- **Claude (prefer project scope):** `claude plugin install relentless@relentless --scope project -y` after `marketplace add` — writes `.claude/settings.json` `enabledPlugins` so collaborators are prompted.
- **Codex 0.165.x:** no project-scope flag on `codex plugin add` (user-level `~/.codex/config.toml` only). Each collaborator runs `codex plugin marketplace add` + `codex plugin add`. Codex (0.165) does not run plugin-bundled hooks. Bootstrap creates the `reviewer`, `qa`, and `documenter` briefs in `.codex/agents/*.toml` only while the matching layer is on (`layers.review`, `layers.qa`, `layers.docs`), and refreshes an existing brief that still has the `relentless:owned` marker. It does not create the orchestrator, implementer, or planner briefs. When `layers.worktrees` or `layers.review` is on, it seeds `.codex/hooks.json`. One-time setup in the Codex TUI, after bootstrap and before the first run: trust the repo folder (Codex loads the project's `.codex/agents/` and hooks only for a trusted project) and, when hooks were seeded, approve each hook once via `/hooks`. `codex exec` sessions started with `--dangerously-bypass-hook-trust` run the hooks regardless of trust. Worktrees need no separate trust.

## Headless / CLI notes

- Claude: `claude -p` buffers stdout when redirected — use `--output-format stream-json` **with `--verbose`** (required on 2.1.x+). Pass large prompts via **stdin**, not argv.
- Codex: `codex plugin list` is very verbose (curated catalog); confirm install amid noise or parse JSON if available. Prefer `~/.codex/plugins/cache/relentless/relentless/<ver>/` as `RELENTLESS_ROOT`.
- Isolated review: pass the bundle via stdin or a file, never `$(cat bundle)` as argv. Prefer `core/scripts/run-isolated-review.sh`. Full spawn commands are in [`harness-profiles.md`](harness-profiles.md).
- See also [`deferred-v1.1.md`](deferred-v1.1.md).
