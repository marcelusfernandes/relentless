# Authorship markers

Every agent or human comment on issues/PRs that advances workflow state MUST include both:

1. A visible emoji prefix on the first line of the comment body:
   - Agent-authored: `🤖`
   - Human / relayed human decision: `☺️`
2. A machine-readable HTML comment (ignored by GitHub UI, parseable by scripts):

```
<!-- relentless:author=agent -->
```

or

```
<!-- relentless:author=human decider="<name-from-setup>" -->
```

The `decider` name comes from `.relentless/config.json` (`decider.name`), **not** from the GitHub account that posts the comment (accounts may be shared).

When the human decides with `/relentless:decide` in Claude or in the Relentless board, that tool posts the ☺️ comment with `author=human` and `decider.name`, even though the GitHub account is shared. Any other comment on the issue records no decision. Agents do not compose the ☺️ comment themselves.
