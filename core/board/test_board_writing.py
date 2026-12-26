"""Test board comments and free-text decisions against an in-memory GitHub client."""

from copy import deepcopy
import unittest
from unittest.mock import Mock, call, patch

from cloud_decisions import CloudDecisions, DecisionError
from github_source import GitHubError
from test_cloud_decisions import ANSWER_AT, FakeClient, OPTIONS, REPOSITORY_URL, REQUEST_AT


INVALID_TEXTS = (
    ("empty", ""),
    ("whitespace", " \n "),
    ("decision marker", 'text <!-- relentless:decision option="1" -->'),
    ("board marker", "<!-- board:request=51 --> text"),
    ("control character", "text\x00"),
    ("too long", "x" * 4001),
)


class BoardWritingTests(unittest.TestCase):
    def setUp(self):
        self.client = FakeClient()
        self.gate = CloudDecisions("owner/dog", 10, 20)
        self.gate.client = self.client
        patcher = patch("cloud_decisions.parse_options", side_effect=lambda *args: deepcopy(OPTIONS))
        patcher.start()
        self.addCleanup(patcher.stop)

    def assert_no_writes(self):
        self.assertEqual(self.client.posts, [])
        self.assertEqual(self.client.label_calls, [])

    def assert_ordinary_comment(self, message):
        [(number, body)] = self.client.posts
        self.assertEqual(number, 7)
        self.assertIn(message, body)
        self.assertNotIn("<!-- relentless:decision", body)
        self.assertNotIn("<!-- board:request", body)
        self.assertEqual(self.client.label_calls, [])

    def test_comment_on_an_open_issue_without_a_request(self):
        self.client.issue_row["labels"] = [{"name": "state:todo"}]
        self.client.comment_rows.clear()
        self.client.event_rows.clear()

        message = "Posso ajudar com a próxima etapa."
        self.assertEqual(self.gate.comment(7, REQUEST_AT, message), {"commented": True})
        self.assert_ordinary_comment(message)

    def test_comment_on_pending_issue_preserves_request_but_invalidates_ticket(self):
        before = self.gate.prepare(7)
        message = "O contexto mudou desde a última conversa."
        self.assertEqual(self.gate.comment(7, REQUEST_AT, message), {"commented": True})
        self.assert_ordinary_comment(message)

        after = self.gate.prepare(7)
        self.assertFalse(after["partial"])
        self.assertEqual(after["requestBody"], before["requestBody"])
        self.assertEqual(after["options"], before["options"])
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, before["ticket"], "1")
        self.assert_ordinary_comment(message)

    def test_comment_rejects_ineligible_issues(self):
        for issue_update in (
            {"pull_request": {"url": REPOSITORY_URL + "/pulls/7"}},
            {"locked": True},
            {"state": "closed"},
            {"updated_at": ANSWER_AT},
            {"labels": self.client.issue_row["labels"] + [{"name": "human:decided"}]},
        ):
            with self.subTest(issue_update=issue_update):
                with patch.dict(self.client.issue_row, issue_update):
                    with self.assertRaises(DecisionError):
                        self.gate.comment(7, REQUEST_AT, "Comentário.")
                self.assert_no_writes()

    def test_closed_issue_rejects_decision_preparation_and_existing_ticket(self):
        for reason in ("completed", "not_planned", "duplicate"):
            for decided in (False, True):
                ticket = self.gate.prepare(7)["ticket"]
                labels = list(self.client.issue_row["labels"])
                if decided:
                    labels.append({"name": "human:decided"})
                with self.subTest(reason=reason, decided=decided), patch.dict(
                    self.client.issue_row, state="closed", state_reason=reason, labels=labels
                ):
                    with self.assertRaises(DecisionError):
                        self.gate.prepare(7)
                    with self.assertRaises(DecisionError):
                        self.gate.confirm(7, ticket, "1")
                    self.assert_no_writes()

    def test_discussion_and_custom_decision_remain_separate(self):
        with patch("cloud_decisions.parse_options", return_value=[]):
            self.gate.comment(7, REQUEST_AT, "Em discussão, não tomei uma decisão.")
            current = self.gate.prepare(7)
            self.assertFalse(current["partial"])
            self.assertEqual(current["options"], [])
            self.gate.confirm(7, current["ticket"], "custom", "Testar **primeiro**.\n\nAguardar a CI.")
        self.assertEqual(len(self.client.posts), 2)
        self.assertNotIn("relentless:decision", self.client.posts[0][1])
        self.assertIn("Testar **primeiro**.\n\nAguardar a CI.", self.client.posts[1][1])
        self.assertNotIn("Em discussão", self.client.posts[1][1])
        self.assertEqual(self.client.label_calls, [7])

    def test_comment_rejects_wrong_account(self):
        self.client.viewer["id"] = 11
        with self.assertRaises(DecisionError):
            self.gate.comment(7, REQUEST_AT, "Comentário.")
        self.assert_no_writes()

    def test_comment_rejects_invalid_text(self):
        for name, message in INVALID_TEXTS:
            with self.subTest(name=name):
                with self.assertRaises(DecisionError):
                    self.gate.comment(7, REQUEST_AT, message)
                self.assert_no_writes()

    def test_free_text_decision_posts_before_adding_label(self):
        ticket = self.gate.prepare(7)["ticket"]
        message = "Reavaliar após receber o orçamento."
        writes = Mock()
        with patch.object(self.client, "post_comment", wraps=self.client.post_comment) as post:
            with patch.object(self.client, "mark_decided", wraps=self.client.mark_decided) as mark:
                writes.attach_mock(post, "post_comment")
                writes.attach_mock(mark, "mark_decided")
                self.assertEqual(self.gate.confirm(7, ticket, "custom", message), {"registered": True})

        [(number, body)] = self.client.posts
        self.assertEqual(number, 7)
        self.assertIn(message, body)
        self.assertIn('<!-- relentless:author=human decider="owner" -->', body)
        self.assertIn('<!-- relentless:decision option="custom" -->', body)
        self.assertEqual(writes.mock_calls, [call.post_comment(7, body), call.mark_decided(7)])

    def test_partial_free_text_decision_blocks_comments_and_recovers_without_body(self):
        ticket = self.gate.prepare(7)["ticket"]
        with patch.object(self.client, "mark_decided", side_effect=GitHubError("falha no label")):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "custom", "Esperar pelo orçamento.")

        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [])
        prepared = self.gate.prepare(7)
        self.assertTrue(prepared["partial"])
        self.assertEqual([option["key"] for option in prepared["options"]], ["custom"])

        with self.assertRaises(DecisionError):
            self.gate.comment(7, ANSWER_AT, "Comentário entre as duas operações.")
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [])

        self.assertEqual(self.gate.confirm(7, prepared["ticket"], "custom"), {"registered": True})
        self.assertEqual(len(self.client.posts), 1)
        self.assertEqual(self.client.label_calls, [7])

    def test_free_text_decision_rejects_invalid_text(self):
        for name, message in INVALID_TEXTS:
            with self.subTest(name=name):
                ticket = self.gate.prepare(7)["ticket"]
                with self.assertRaises(DecisionError):
                    self.gate.confirm(7, ticket, "custom", message)
                self.assert_no_writes()


if __name__ == "__main__":
    unittest.main()
