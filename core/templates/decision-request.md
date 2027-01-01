# Decision request template

Use this exact structure in the issue comment whenever an agent applies `human:pending`
(and usually `state:blocked`). The human should be able to decide with only the issue number and an option number.

```markdown
🤖 Decision needed

<!-- relentless:author=agent -->
<!-- relentless:decision-request -->

**To answer:** type `/relentless:decide <issue number> <option number>` in Claude Code, in this repository (for example `/relentless:decide 12 1`), or open this issue in the Relentless board and confirm your decision there. An answer typed in Codex is not recorded; use one of these two.

A comment here can add context, but it does not record your decision.

## Question
<One clear question the human must answer.>

## Context
<Short background: why this blocks progress, constraints, links to issue/PR.>

## Options

### 1. <Short label>
- **Pros:** …
- **Cons:** …
- **Changes:** …
- **Affects:** … (code, milestones, other ADRs)
- **Risks:** …
- **Cost of reverting:** …

### 2. <Short label>
- **Pros:** …
- **Cons:** …
- **Changes:** …
- **Affects:** … (code, milestones, other ADRs)
- **Risks:** …
- **Cost of reverting:** …

### 3. <Short label>   <!-- add more as needed; keep numbered -->
- **Pros:** …
- **Cons:** …
- **Changes:** …
- **Affects:** … (code, milestones, other ADRs)
- **Risks:** …
- **Cost of reverting:** …

## Recommendation
**Option <N>** — <one or two sentences of agent reasoning.>

---
Agents do not record the answer. They post with the same GitHub account as you, so a comment alone does not prove who decided.
```

Rules:
- Keep **To answer** first, and replace `<issue number>` with the number of this issue.
- When the request has a proposed ADR, add `--adr <path>` to the **To answer** command (for example `/relentless:decide 12 1 --adr docs/decisions/adr/0004-example.md`), so the ADR is accepted in the same step. Say there that the file must exist in the checkout where the command is typed, and that after a board decision the ADR stays proposed until the orchestrator marks it accepted.
- Always number options starting at 1.
- Every option MUST have short pros and cons, what changes, what it affects (code, milestones, other ADRs), the risks, and the cost of reverting.
- Always include an explicit recommendation with reasoning.
- Do not apply `human:pending` without posting this template first (same comment or immediately before the label change).
- Do not remove `human:pending` by deleting the label. Only the human's decision, recorded with `/relentless:decide` in Claude or in the Relentless board, flips it to `human:decided`. A comment on the issue does not.
