"""Exercise the Cloud decision gate without invoking the GitHub CLI."""

from copy import deepcopy
import unittest
from unittest.mock import patch

from cloud_decisions import CloudDecisions, DecisionError
from github_source import GitHubError


OWNER = {"id": 10, "login": "owner", "type": "User"}
BOT = {"id": 20, "login": "test[bot]", "type": "Bot"}
REPOSITORY_URL = "https://api.github.com/repos/owner/dog"
REQUEST_AT = "2026-02-01T12:00:00Z"
ANSWER_AT = "2026-02-01T12:01:00Z"
OPTIONS = [
    {"key": "1", "title": "Launch", "detail": "Details", "recommended": True},
    {"key": "2", "title": "Hold", "detail": "", "recommended": False},
]


class FakeClient:
    def __init__(self):
        self.viewer = dict(OWNER)
        self.repo = {"full_name": "owner/dog", "permissions": {"push": True}, "owner": OWNER}
        self.issue_row = {
            "id": 61,
            "number": 7,
            "state": "open",
            "labels": [{"name": "state:blocked"}, {"name": "human:pending"}],
            "repository_url": REPOSITORY_URL,
            "updated_at": REQUEST_AT,
        }
        self.comment_rows = [{
            "id": 51,
            "body": (
                "🤖\n<!-- relentless:author=agent -->\n"
                "<!-- relentless:decision-request -->\n<!-- relentless-cloud:agent -->\n"
                "Escolha uma opção."
            ),
            "created_at": REQUEST_AT,
            "updated_at": REQUEST_AT,
            "author_association": "NONE",
            "user": BOT,
        }]
        self.event_rows = [{
            "id": 41,
            "event": "labeled",
            "label": {"name": "human:pending"},
            "actor": BOT,
            "created_at": REQUEST_AT,
        }]
        self.posts = []
        self.label_calls = []

    def user(self):
        return deepcopy(self.viewer)

    def repository(self):
        return deepcopy(self.repo)

    def issue(self, number):
        return deepcopy(self.issue_row)

    def comments(self, number):
        return deepcopy(self.comment_rows)

    def events(self, number):
        return deepcopy(self.event_rows)

    def post_comment(self, number, body):
        self.posts.append((number, body))
        row = {
            "id": 51 + len(self.posts),
            "body": body,
            "created_at": ANSWER_AT,
            "updated_at": ANSWER_AT,
            "author_association": "OWNER",
            "user": deepcopy(self.viewer),
        }
        self.comment_rows.append(row)
        self.issue_row["updated_at"] = ANSWER_AT
        return deepcopy(row)

    def mark_decided(self, number):
        self.label_calls.append(number)
        self.issue_row["labels"].append({"name": "human:decided"})
        return deepcopy(self.issue_row["labels"])


class CloudDecisionTests(unittest.TestCase):
    def setUp(self):
        self.client = FakeClient()
        self.gate = CloudDecisions("owner/dog", decider_id=10, bot_id=20)
        self.gate.client = self.client
        patcher = patch("cloud_decisions.parse_options", side_effect=lambda *args: deepcopy(OPTIONS))
        patcher.start()
        self.addCleanup(patcher.stop)

    def assert_no_writes(self):
        self.assertEqual(self.client.posts, [])
        self.assertEqual(self.client.label_calls, [])

    def test_prepare_and_confirm(self):
        prepared = self.gate.prepare(7)
        self.assertEqual(prepared["login"], "owner")
        self.assertIs(prepared["partial"], False)
        self.assert_no_writes()
        self.assertEqual(len(prepared["options"]), len(OPTIONS))
        for option, expected in zip(prepared["options"], OPTIONS):
            self.assertEqual({key: option[key] for key in expected}, expected)
            self.assertIsInstance(option["preview"], str)

        result = self.gate.confirm(7, prepared["ticket"], "1")
        self.assertIs(result["registered"], True)
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.posts[0][0], 7)
        self.assertEqual(self.client.label_calls, [7])
        self.assertEqual(
            {label["name"] for label in self.client.issue_row["labels"]},
            {"human:pending", "human:decided", "state:blocked"},
        )

    def test_label_failure_allows_resuming_without_second_comment(self):
        ticket = self.gate.prepare(7)["ticket"]
        with patch.object(self.client, "mark_decided", side_effect=GitHubError("falha no label")):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "1")
        self.assertEqual(len(self.client.posts), 1)
        prepared = self.gate.prepare(7)
        self.assertIs(prepared["partial"], True)
        self.assertIs(self.gate.confirm(7, prepared["ticket"], "1")["registered"], True)
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [7])

    def test_bot_followup_keeps_partial_decision_and_invalidates_old_ticket(self):
        ticket = self.gate.prepare(7)["ticket"]
        with patch.object(self.client, "mark_decided", side_effect=GitHubError("falha no label")):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "1")
        stale = self.gate.prepare(7)["ticket"]
        self.client.comment_rows.append(dict(self.client.comment_rows[0], id=53,
                                             body="Run status update", created_at=ANSWER_AT,
                                             updated_at=ANSWER_AT))
        with self.assertRaisesRegex(DecisionError, "Aguarde a retomada"):
            self.gate.comment(7, ANSWER_AT, "Unrelated comment")
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, stale, "1")
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [])
        prepared = self.gate.prepare(7)
        self.assertTrue(prepared["partial"])
        self.assertEqual([option["key"] for option in prepared["options"]], ["1"])
        self.assertTrue(self.gate.confirm(7, prepared["ticket"], "1")["registered"])
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [7])

    def test_new_bot_request_supersedes_partial_decision(self):
        ticket = self.gate.prepare(7)["ticket"]
        with patch.object(self.client, "mark_decided", side_effect=GitHubError("falha no label")):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "1")
        stale = self.gate.prepare(7)["ticket"]
        self.client.comment_rows.append(dict(self.client.comment_rows[0], id=53,
                                             created_at=ANSWER_AT, updated_at=ANSWER_AT))
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, stale, "1")
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [])
        self.assertFalse(self.gate.prepare(7)["partial"])

    def test_rejects_stale_ticket_before_posting(self):
        ticket = self.gate.prepare(7)["ticket"]
        self.client.comment_rows[0]["body"] += "\nPedido editado."
        self.client.comment_rows[0]["updated_at"] = ANSWER_AT
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, ticket, "1")
        self.assert_no_writes()

    def test_rejects_unknown_choice(self):
        ticket = self.gate.prepare(7)["ticket"]
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, ticket, "3")
        self.assert_no_writes()

    def test_rejects_ineligible_issues(self):
        for issue_update in (
            {"labels": [{"name": "state:todo"}, {"name": "human:pending"}]},
            {"pull_request": {"url": REPOSITORY_URL + "/pulls/7"}},
        ):
            with self.subTest(issue_update=issue_update):
                with patch.dict(self.client.issue_row, issue_update):
                    with self.assertRaises(DecisionError):
                        self.gate.prepare(7)
                self.assert_no_writes()

    def test_review_issue_preserves_review_labels(self):
        original_labels = {"state:review", "review:approved", "human:pending"}
        self.client.issue_row["labels"] = [{"name": name} for name in sorted(original_labels)]
        ticket = self.gate.prepare(7)["ticket"]
        self.assertIs(self.gate.confirm(7, ticket, "1")["registered"], True)
        self.assertEqual(
            {label["name"] for label in self.client.issue_row["labels"]},
            original_labels | {"human:decided"},
        )

    def test_rejects_request_from_other_author(self):
        self.client.comment_rows[0]["user"] = {**BOT, "id": 21}
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)
        self.assert_no_writes()

    def test_rejects_different_authenticated_account(self):
        self.client.viewer["id"] = 11
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)
        self.assert_no_writes()

    def test_rejects_duplicate_confirmation(self):
        ticket = self.gate.prepare(7)["ticket"]
        self.assertIs(self.gate.confirm(7, ticket, "1")["registered"], True)
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, ticket, "1")
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [7])

    def test_transport_failure_during_reads_prevents_writes(self):
        for method in ("user", "repository", "issue", "comments", "events"):
            with self.subTest(method=method):
                with patch.object(self.client, method, side_effect=GitHubError("falha na consulta")):
                    with self.assertRaises(GitHubError):
                        self.gate.prepare(7)
                self.assert_no_writes()

    def test_failed_comment_does_not_add_label(self):
        ticket = self.gate.prepare(7)["ticket"]
        with patch.object(self.client, "post_comment", side_effect=GitHubError("falha no comentário")):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "1")
        self.assert_no_writes()

    def test_read_failure_after_comment_leaves_label_untouched(self):
        ticket = self.gate.prepare(7)["ticket"]
        issue = self.client.issue

        def issue_after_post(number):
            if self.client.posts:
                raise GitHubError("falha na revalidação")
            return issue(number)

        with patch.object(self.client, "issue", side_effect=issue_after_post):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "1")
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [])

    def test_other_tab_cannot_answer_twice(self):
        first, second = (self.gate.prepare(7)["ticket"] for _ in range(2))
        self.gate.confirm(7, first, "2")
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, second, "1")
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [7])

    def test_different_issue_and_expired_tickets_fail_before_write(self):
        ticket = self.gate.prepare(7)["ticket"]
        with self.assertRaises(DecisionError):
            self.gate.confirm(8, ticket, "1")
        with patch("cloud_decisions.time.monotonic", return_value=50):
            ticket = self.gate.prepare(7)["ticket"]
        with patch("cloud_decisions.time.monotonic", return_value=351):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "1")
        self.assert_no_writes()

    def test_comment_between_writes_cannot_become_the_decision(self):
        ticket = self.gate.prepare(7)["ticket"]
        post = self.client.post_comment

        def race(number, body):
            row = post(number, body)
            self.client.comment_rows.append(dict(row, id=74, body="New unrelated comment"))
            return row

        with patch.object(self.client, "post_comment", side_effect=race):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "1")
        self.assertEqual(self.client.label_calls, [])
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)

    def test_already_answered_and_reopened_old_request_are_rejected(self):
        self.client.issue_row["labels"].append({"name": "human:decided"})
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)
        self.client.issue_row["labels"].pop()
        self.client.event_rows.append(dict(self.client.event_rows[0], id=45,
                                           created_at=ANSWER_AT, label={"name": "human:decided"}))
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)
        self.assert_no_writes()


class DecisionIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.gate = CloudDecisions("owner/dog", decider_id=10, bot_id=20)
        self.client = self.gate.client = FakeClient()

    def add_options(self, *titles):
        self.client.comment_rows[0]["body"] += "\n\n## Options\n" + "\n".join(
            f"{number}. {title}" for number, title in enumerate(titles, start=1)
        )

    def test_unsafe_choice_is_hidden_without_renumbering_safe_choice(self):
        self.add_options("Atualizar @org/pacote", "Manter atual")
        prepared = self.gate.prepare(7)
        self.assertEqual([option["key"] for option in prepared["options"]], ["2"])
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, prepared["ticket"], "1")
        self.assertEqual(self.client.posts, [])
        self.assertEqual(self.client.label_calls, [])

        prepared = self.gate.prepare(7)
        self.assertTrue(self.gate.confirm(7, prepared["ticket"], "2")["registered"])
        self.assertEqual(self.client.posts, [(7, prepared["options"][0]["preview"])])
        self.assertIn("**option 2** — Manter atual", self.client.posts[0][1])
        self.assertNotIn("@org/pacote", self.client.posts[0][1])
        self.assertEqual(self.client.label_calls, [7])

    def test_written_decision_when_all_numbered_choices_are_unsafe(self):
        self.add_options("Atualizar @org/pacote", "Use <tag", "Use >tag", "Use \t tab",
                         "Use \x7f DEL", "` `")
        prepared = self.gate.prepare(7)
        self.assertEqual(prepared["options"], [])
        self.assertFalse(prepared["partial"])
        self.assertTrue(self.gate.confirm(7, prepared["ticket"], "custom", "Manter")["registered"])
        [(number, body)] = self.client.posts
        self.assertEqual(number, 7)
        self.assertTrue(body.startswith("☺️ **Decisão**\n\nManter"))
        self.assertNotIn("@org/pacote", body)
        self.assertEqual(self.client.label_calls, [7])

    def test_request_that_loses_verification_cannot_confirm_written_decision(self):
        self.add_options("Atualizar @org/pacote", "Use <tag>")
        prepared = self.gate.prepare(7)
        self.client.event_rows[0]["actor"] = OWNER
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, prepared["ticket"], "custom", "Manter")
        self.assertEqual(self.client.posts, [])
        self.assertEqual(self.client.label_calls, [])

    def test_stop_report_records_continue_only_after_human_confirmation(self):
        gate = CloudDecisions("owner/dog", decider_id=10, bot_id=20)
        gate.client = FakeClient()
        gate.client.comment_rows[0]["body"] = """🤖 Decision needed
<!-- relentless:author=agent -->
<!-- relentless:decision-request -->

**Run stopped before it finished: `model_error`**

**To resume:** comment a short decision (for example `continue`) and apply the `human:decided` label.
**To stop:** close the issue or leave it blocked.
<!-- relentless-cloud:agent -->
"""
        preview = gate.prepare(7)
        self.assertEqual([o["key"] for o in preview["options"]], ["continue"])
        self.assertEqual(gate.client.posts, [])
        self.assertEqual(gate.client.label_calls, [])
        gate.confirm(7, preview["ticket"], "continue")
        [(number, body)] = gate.client.posts
        self.assertEqual(number, 7)
        self.assertEqual(preview["options"][0]["preview"], body)
        self.assertTrue(body.startswith("☺️ continue"))
        self.assertIn('<!-- relentless:author=human decider="owner" -->', body)
        self.assertNotIn("author=agent", body)
        self.assertNotIn("relentless-cloud:agent", body)
        self.assertEqual(gate.client.label_calls, [7])


if __name__ == "__main__":
    unittest.main()
