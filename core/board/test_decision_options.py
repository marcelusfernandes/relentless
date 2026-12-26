import unittest

from decision_options import parse_options


REQUEST = """🤖 Decision needed

## Blocker: test failed on a PR

## Options (agent-executable)

1. **Push a fresh commit on `example/main`**: Trigger another run.
   - *Affects*: Branch head
   - *Risk*: Another review
2. **Retry investigation**: Re-check logs.
3. **Close issue and stop work**: Stop the run.

## Recommendation

**Option 2** — Re-check the logs before proceeding.
"""


class ChoiceParserTests(unittest.TestCase):
    def test_numbered_actions_and_recommendation(self):
        options = parse_options(REQUEST)
        self.assertEqual([o["key"] for o in options], ["1", "2", "3"])
        self.assertEqual([o["recommended"] for o in options], [False, True, False])
        self.assertEqual(options[0]["title"], "Push a fresh commit on `example/main`")
        self.assertEqual(options[0]["detail"],
                         "Trigger another run.\n- *Affects*: Branch head\n- *Risk*: Another review")
        self.assertEqual(options[-1]["detail"], "Stop the run.")

    def test_nested_heading(self):
        sub = REQUEST.replace("## Options (agent-executable)", "### Options")
        self.assertEqual(parse_options(sub), parse_options(REQUEST))

    def test_standard_template(self):
        options = parse_options("## Options\n\n### 1. First\n- **Pros:** Fast\n"
                                "### 2. Next\n- **Pros:** Safe\n## Recommendation\n**Option 1**")
        self.assertEqual([o["title"] for o in options], ["First", "Next"])
        self.assertTrue(options[0]["recommended"])
        self.assertEqual(options[1]["detail"], "- **Pros:** Safe")

    def test_rejects_ambiguous_requests(self):
        for body in ("", "Use `continue`", "## Options\n1. **Only**",
                     "```md\n" + REQUEST + "```", REQUEST + REQUEST,
                     REQUEST.replace("2. **Retry", "1. **Retry"),
                     REQUEST.replace("2. **Retry", "5. **Retry"),
                     REQUEST.replace("**Retry investigation**", "**Retry investigation"),
                     REQUEST.replace("## Options (agent-executable)", "## Examples")):
            with self.subTest(body=body):
                self.assertEqual(parse_options(body), [])
