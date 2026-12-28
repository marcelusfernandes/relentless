"""Local board behavior with a GitHub account, no bot and no external writes."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from board_writes import DecisionError
from github_source import GitHubError
from local_decisions import LocalDecisions
from test_cloud_decisions import FakeClient, OWNER, REQUEST_AT


class LocalTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.origin = Mock(return_value="owner/dog")
        self.gate = LocalDecisions("owner/dog", 90, OWNER, self.root, self.origin)
        notices = patch("board_events.record")
        self.notify = notices.start()
        self.addCleanup(notices.stop)
        self.gh = self.gate.client = FakeClient()
        self.gh.repo["id"] = 90
        self.gh.issue_row.update(title="Check screen readers", body="Record and sign off QA.")
        self.gh.issue_row["labels"].append({"name": "accessibility"})
        self.gh.event_rows[0]["actor"] = OWNER
        self.gh.comment_rows.clear()
        self.gh.finish_local_decision = Mock()

    def configure(self, login):
        self.gate.config.parent.mkdir(exist_ok=True)
        self.gate.config.write_text(json.dumps({"decider": {"name": "María", "github": login}}))

    def request(self):
        self.gh.comment_rows.append(dict(
            id=51, created_at=REQUEST_AT, updated_at=REQUEST_AT, user=OWNER,
            body="🤖 Decision needed\n<!-- relentless:author=agent -->\n"
                 "<!-- relentless:decision-request -->\n## Options\n### 1. Ship\n### 2. Wait",
        ))

    def test_pending_without_comments_free_text(self):
        data = self.gate.prepare(7)
        self.assertEqual(data["options"], [])
        self.assertTrue(data["unstructured"])
        self.assertEqual(data["updatedAt"], REQUEST_AT)
        self.assertFalse(self.gh.posts)
        other = self.gate.prepare(7)
        self.assertEqual(self.gate.confirm(7, data["ticket"], "custom", "Wait for QA."), {"registered": True})
        for ticket in (data["ticket"], other["ticket"]):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, ticket, "custom", "Try again")
        self.assertEqual(len(self.gh.posts), 1)
        self.assertIn("Wait for QA.", self.gh.posts[0][1])
        self.assertIn('<!-- relentless:decision option="custom" -->', self.gh.posts[0][1])
        self.assertIn('<!-- board:pending=41 -->', self.gh.posts[0][1])
        self.gh.finish_local_decision.assert_called_once_with(
            7, {"state:blocked", "human:pending", "accessibility"})
        self.notify.assert_called_once_with("owner/dog", 7, "decision", 52)

    def test_numbered_decision_uses_configured_name_and_authenticated_login(self):
        self.configure("OwNeR")
        self.request()
        self.gh.issue_row["labels"][0]["name"] = "state:review"
        data = self.gate.prepare(7)
        self.assertEqual(data["login"], "owner")
        self.assertEqual([o["key"] for o in data["options"]], ["1", "2"])
        self.gate.confirm(7, data["ticket"], "2")
        self.assertIn('decider="María"', self.gh.posts[0][1])
        self.assertIn('option="2"', self.gh.posts[0][1])
        self.assertIn('Wait', self.gh.posts[0][1])

    def test_discussion_by_non_decider_does_not_change_labels(self):
        self.configure("other")
        self.gh.repo["permissions"] = {"pull": True}
        self.gate.comment(7, REQUEST_AT, "Revisar o prazo.")
        self.assertIn("<!-- relentless:discussion -->", self.gh.posts[0][1])
        self.assertNotIn("relentless:decision", self.gh.posts[0][1])
        self.notify.assert_called_once_with("owner/dog", 7, "comment", 52)
        with self.assertRaisesRegex(DecisionError, "@other"):
            self.gate.prepare(7)
        self.gh.finish_local_decision.assert_not_called()

    def test_an_ordinary_comment_invalidates_an_open_preview(self):
        data = self.gate.prepare(7)
        self.gate.comment(7, REQUEST_AT, "Ainda não decidi.")
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, data["ticket"], "custom", "Sim")
        self.assertFalse(self.gate.prepare(7)["partial"])
        self.gh.finish_local_decision.assert_not_called()

    def test_organization_admin_and_explicit_decider(self):
        self.gh.repo["owner"] = {"type": "Organization", "id": 99}
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)
        self.gh.repo["permissions"]["admin"] = True
        self.assertEqual(self.gate.prepare(7)["login"], "owner")
        self.configure("other")
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)
        self.configure("owner")
        self.gh.repo["permissions"] = {"triage": True}
        self.assertEqual(self.gate.prepare(7)["login"], "owner")
        self.gh.repo["permissions"] = {"pull": True}
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)

    def test_bad_config_fails_closed_only_for_decisions(self):
        self.configure("owner")
        for config in ('{}', '{', '{"decider":{"github":"owner","name":"x-->"}}'):
            self.gate.config.write_text(config)
            with self.assertRaises(DecisionError):
                self.gate.prepare(7)
        self.gate.comment(7, REQUEST_AT, "Contexto")

    def test_cloud_cannot_be_downgraded_to_a_local_decision(self):
        self.gh.comment_rows = FakeClient().comment_rows
        with self.assertRaisesRegex(DecisionError, "Cloud"):
            self.gate.prepare(7)
        with self.assertRaisesRegex(DecisionError, "Cloud"):
            self.gate.comment(7, REQUEST_AT, "Teste")
        self.gh.comment_rows.clear()
        self.gh.event_rows[0]["actor"] = {"id": 20, "type": "Bot"}
        with self.assertRaises(DecisionError):
            self.gate.prepare(7)
        self.assertFalse(self.gh.posts)

    def test_no_options_from_old_or_unrelated_requests(self):
        self.request()
        for change in (dict(user=dict(OWNER, id=15)), dict(created_at="2025-01-01T01:00:00Z")):
            with patch.dict(self.gh.comment_rows[0], change):
                data = self.gate.prepare(7)
                self.assertTrue(data["unstructured"])
                with self.assertRaises(DecisionError):
                    self.gate.confirm(7, data["ticket"], "1")
        self.assertFalse(self.gh.posts)

    def test_ticket_binds_issue_question_origin_account_and_active_label_event(self):
        self.request()
        for target, change in (
            (self.gh.issue_row, dict(id=62)), (self.gh.issue_row, dict(body="Edited")),
            (self.gh.issue_row, dict(state="closed")), (self.gh.issue_row, dict(locked=True)),
            (self.gh.issue_row, dict(pull_request={})), (self.gh.issue_row, dict(labels=[])),
            (self.gh.issue_row, dict(labels=self.gh.issue_row["labels"] + [{"name": "state:review"}])),
            (self.gh.issue_row, dict(labels=self.gh.issue_row["labels"] + [{"name": "human:decided"}])),
            (self.gh.viewer, dict(id=3)), (self.gh.viewer, dict(login="other")),
            (self.gh.repo, dict(id=91)), (self.gh.repo, dict(archived=True)),
            (self.gh.comment_rows[0], dict(body="Changed")),
            (self.gh.event_rows[0], dict(id=999)),
        ):
            data = self.gate.prepare(7)
            with self.subTest(change=change), patch.dict(target, change), self.assertRaises(DecisionError):
                self.gate.confirm(7, data["ticket"], "1")
        data = self.gate.prepare(7)
        self.origin.return_value = "other/repo"
        with self.assertRaises(DecisionError):
            self.gate.confirm(7, data["ticket"], "1")
        with self.assertRaises(DecisionError):
            self.gate.comment(7, REQUEST_AT, "Nota")
        self.assertFalse(self.gh.posts)
        self.notify.assert_not_called()

    def test_label_failure_after_answer_can_retry_without_comment_duplication(self):
        self.gh.finish_local_decision.side_effect = GitHubError("Offline")
        with self.assertRaisesRegex(DecisionError, "Resposta salva"):
            self.gate.confirm(7, self.gate.prepare(7)["ticket"], "custom", "Priorizar testes")
        self.notify.assert_not_called()
        self.gh.finish_local_decision.side_effect = None
        retry = self.gate.prepare(7)
        self.assertTrue(retry["partial"])
        self.assertIn("Priorizar testes", retry["options"][0]["preview"])
        self.gate.confirm(7, retry["ticket"], "custom")
        self.assertEqual(len(self.gh.posts), 1)
        self.notify.assert_called_once_with("owner/dog", 7, "decision", 52)

    def test_revalidation_refuses_changed_pending_before_labels(self):
        post = self.gh.post_comment

        def changed(number, text):
            row = post(number, text)
            self.gh.event_rows[0]["id"] += 1
            return row

        self.gh.post_comment = changed
        with self.assertRaisesRegex(DecisionError, "revalidar"):
            self.gate.confirm(7, self.gate.prepare(7)["ticket"], "custom", "Hold")
        self.gh.finish_local_decision.assert_not_called()
        self.notify.assert_not_called()
        self.assertFalse(self.gate.prepare(7)["partial"])

    def test_forbidden_text_and_unconfirmed_posts_never_release_pending(self):
        for body in (" ", "<!-- relentless:decision -->", "a"*3701):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, self.gate.prepare(7)["ticket"], "custom", body)
        with patch.object(self.gh, "post_comment", side_effect=GitHubError("Unavailable")):
            with self.assertRaises(DecisionError):
                self.gate.confirm(7, self.gate.prepare(7)["ticket"], "custom", "Hold")
        self.gh.finish_local_decision.assert_not_called()
        self.notify.assert_not_called()
