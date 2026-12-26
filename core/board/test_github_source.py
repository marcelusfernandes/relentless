import json
import subprocess
import unittest
from unittest.mock import patch

from github_source import GitHubError, comments, history, list_issues, validate_repo


REPO = "marcelusfernandes/relentless"


def issue(number, labels=(), **fields):
    return {
        "number": number,
        "title": "Título",
        "body": None,
        "state": "open",
        "labels": [{"name": label} for label in labels],
        "milestone": None,
        "assignee": None,
        "user": {"login": "autor"},
        "updated_at": "2026-01-01T12:00:00-03:00",
        "comments": 3,
        "html_url": f"https://github.com/{REPO}/issues/{number}",
        **fields,
    }


@patch("github_source.subprocess.run")
class GitHubSourceTest(unittest.TestCase):
    def assert_read_call(self, run, endpoint):
        args, kwargs = run.call_args
        self.assertEqual(args[0], [
            "gh", "api", "--hostname", "github.com", "--method", "GET",
            "--paginate", "--slurp", endpoint,
        ])
        self.assertIs(kwargs["stdin"], subprocess.DEVNULL)
        self.assertIs(kwargs["stderr"], subprocess.DEVNULL)
        self.assertFalse(kwargs.get("shell", False))
        self.assertGreater(kwargs["timeout"], 0)
        self.assertEqual(kwargs["env"]["GH_PROMPT_DISABLED"], "1")

    def test_issues_across_pages(self, run):
        run.return_value.stdout = json.dumps([
            [issue(1, ("state:blocked", "human:pending", "bug"),
                   milestone={"title": "Entrega"}, assignee={"login": "pessoa"}),
             {"pull_request": {}}],
            [issue(2, ("state:todo", "human:pending"), state="closed"),
             issue(3, ("state:todo", "state:in-progress")),
             issue(4), issue(5, ("state:review", "state:typo"))],
        ])
        rows = list_issues(REPO)
        self.assertEqual([row["number"] for row in rows], [1, 2, 3, 4, 5])
        self.assertEqual(rows[0], {
            "number": 1, "title": "Título", "body": "", "state": "blocked",
            "githubState": "open", "githubStateReason": None, "stateConflicts": [],
            "labels": ["state:blocked", "human:pending", "bug"], "type": "bug",
            "milestone": "Entrega", "assignee": "pessoa", "author": "autor",
            "updatedAt": "2026-01-01T15:00:00Z", "commentCount": 3,
            "pending": True, "url": f"https://github.com/{REPO}/issues/1",
        })
        self.assertEqual([row["state"] for row in rows[1:]], ["done", "none", "none", "none"])
        self.assertFalse(rows[1]["pending"])
        self.assertEqual(rows[1]["type"], "issue")
        self.assert_read_call(run, f"repos/{REPO}/issues?state=all&per_page=100")

    def test_issue_180_clears_conflict_when_closed_with_state_done(self, run):
        labels = ("documentation", "human:decided", "state:done", "merge:human")
        run.return_value.stdout = json.dumps([[issue(180, labels)]])
        [before] = list_issues(REPO)
        run.return_value.stdout = json.dumps([[
            issue(180, labels, state="closed", state_reason="completed"),
        ]])
        [after] = list_issues(REPO)

        self.assertEqual((before["githubState"], after["githubState"]), ("open", "closed"))
        self.assertEqual((before["githubStateReason"], after["githubStateReason"]), (None, "completed"))
        self.assertEqual((before["state"], after["state"]), ("done", "done"))
        self.assertEqual(before["stateConflicts"], ["open-with-done"])
        self.assertEqual(after["stateConflicts"], [])
        self.assertEqual(before["labels"], after["labels"])

    def test_issue_state_conflicts_preserve_board_columns(self, run):
        cases = [
            ("closed", (), "done", ["closed-without-done"]),
            ("closed", ("state:review",), "done", ["closed-without-done"]),
            ("closed", ("state:done", "state:blocked"), "done", ["multiple-state-labels"]),
            ("closed", ("state:review", "state:blocked"), "done",
             ["multiple-state-labels", "closed-without-done"]),
            ("open", ("state:review", "state:blocked"), "none", ["multiple-state-labels"]),
            ("open", ("state:done", "state:blocked"), "none",
             ["multiple-state-labels", "open-with-done"]),
            ("open", ("state:review", "state:typo"), "none", ["multiple-state-labels"]),
            ("open", ("state:review",), "review", []),
            ("open", (), "none", []),
        ]
        run.return_value.stdout = json.dumps([[
            issue(number, labels, state=native)
            for number, (native, labels, _, _) in enumerate(cases, 1)
        ]])

        for row, (native, labels, column, conflicts) in zip(list_issues(REPO), cases):
            with self.subTest(native=native, labels=labels):
                self.assertEqual(row["githubState"], native)
                self.assertEqual(row["state"], column)
                self.assertEqual(row["stateConflicts"], conflicts)

    def test_issue_closure_reason_only_changes_missing_done_check(self, run):
        cases = [
            ("completed", (), ["closed-without-done"]),
            ("not_planned", (), []),
            ("duplicate", ("state:todo",), []),
            ("not_planned", ("state:todo", "state:blocked"), ["multiple-state-labels"]),
            ("duplicate", ("state:done", "state:review"), ["multiple-state-labels"]),
            (None, (), ["closed-without-done"]),
        ]
        run.return_value.stdout = json.dumps([[
            issue(number, labels, state="closed", state_reason=reason)
            for number, (reason, labels, _) in enumerate(cases, 1)
        ]])

        for row, (reason, labels, conflicts) in zip(list_issues(REPO), cases):
            with self.subTest(reason=reason, labels=labels):
                self.assertEqual(row["githubState"], "closed")
                self.assertEqual(row["githubStateReason"], reason)
                self.assertEqual(row["state"], "done")
                self.assertEqual(row["stateConflicts"], conflicts)

    def test_closed_issue_preserves_pending_decision_without_offering_decision_flow(self, run):
        for reason in ("completed", "not_planned", "duplicate", None):
            for decided in (False, True):
                labels = ["state:done", "human:pending"]
                if decided:
                    labels.append("human:decided")
                with self.subTest(reason=reason, decided=decided):
                    run.return_value.stdout = json.dumps([[
                        issue(7, labels, state="closed", state_reason=reason),
                    ]])
                    [row] = list_issues(REPO)
                    self.assertEqual(row["state"], "done")
                    self.assertEqual(row["githubStateReason"], reason)
                    self.assertEqual(row["labels"], labels)
                    self.assertFalse(row["pending"])
                    self.assertEqual(row["stateConflicts"], ["closed-with-pending-decision"])

        run.return_value.stdout = json.dumps([[
            issue(7, ("state:blocked", "human:pending")),
            issue(8, ("state:blocked", "human:pending"), state="closed", state_reason="completed"),
            issue(9, ("state:blocked", "human:pending"), state="closed", state_reason="not_planned"),
        ]])
        opened, completed, not_planned = list_issues(REPO)
        self.assertTrue(opened["pending"])
        self.assertEqual(opened["stateConflicts"], [])
        self.assertEqual(completed["stateConflicts"], ["closed-without-done", "closed-with-pending-decision"])
        self.assertEqual(not_planned["stateConflicts"], ["closed-with-pending-decision"])

    def test_comments_across_pages(self, run):
        run.return_value.stdout = json.dumps([
            [{"user": {"login": "pessoa"}, "body": "Olá", "created_at": "2025-01-02T01:00:00Z"}],
            [{"user": None, "body": None, "created_at": "2025-01-02T00:00:00-03:00"}],
        ])
        self.assertEqual(comments(REPO, 42), [
            {"author": "pessoa", "body": "Olá", "at": "2025-01-02T01:00:00Z"},
            {"author": "", "body": "", "at": "2025-01-02T03:00:00Z"},
        ])
        self.assert_read_call(run, f"repos/{REPO}/issues/42/comments?per_page=100")

    def test_history_swaps_across_pages_and_removes_only_state(self, run):
        def event(kind, second, label, actor="pessoa"):
            return {
                "event": kind, "created_at": f"2026-01-01T12:00:{second:02d}-03:00",
                "label": {"name": label}, "actor": {"login": actor} if actor else None,
            }

        run.return_value.stdout = json.dumps([
            [event("labeled", 1, "state:todo"), event("unlabeled", 2, "state:todo")],
            [event("labeled", 2, "bug"), event("labeled", 2, "state:in-progress"),
             event("labeled", 3, "state:review"),
             event("unlabeled", 3, "state:in-progress"),
             event("unlabeled", 4, "state:review", actor=None)],
        ])
        self.assertEqual(history(REPO, 42), [
            {"from": None, "to": "todo", "at": "2026-01-01T15:00:01Z", "actor": "pessoa"},
            {"from": "todo", "to": "in-progress", "at": "2026-01-01T15:00:02Z", "actor": "pessoa"},
            {"from": "in-progress", "to": "review", "at": "2026-01-01T15:00:03Z", "actor": "pessoa"},
            {"from": "review", "to": "none", "at": "2026-01-01T15:00:04Z", "actor": ""},
        ])
        self.assert_read_call(run, f"repos/{REPO}/issues/42/events?per_page=100")

    def test_history_close_and_reopen_use_only_observed_states(self, run):
        events = [
            {"event": "labeled", "label": {"name": "state:review"}},
            {"event": "closed"},
            {"event": "reopened"},
            {"event": "unlabeled", "label": {"name": "state:review"}},
            {"event": "labeled", "label": {"name": "state:done"}},
            {"event": "closed"},
        ]
        for index, event in enumerate(events, 1):
            event["created_at"] = f"2026-01-01T00:00:{index:02d}Z"
        run.return_value.stdout = json.dumps([events[:3], list(reversed(events[3:]))])
        self.assertEqual(
            [(entry["from"], entry["to"]) for entry in history(REPO, 42)],
            [(None, "review"), ("review", "done"), ("done", "review"),
             ("review", "none"), ("none", "done")],
        )

    def test_history_without_labels_does_not_invent_stages(self, run):
        run.return_value.stdout = json.dumps([[
            {"event": "closed", "created_at": "2026-01-01T00:00:01Z"},
            {"event": "reopened", "created_at": "2026-01-01T00:00:02Z"},
            {"event": "closed", "created_at": "2026-01-01T00:00:03Z"},
        ]])
        self.assertEqual(
            [(entry["from"], entry["to"]) for entry in history(REPO, 42)],
            [(None, "done"), ("done", "none"), ("none", "done")],
        )

    def test_invalid_arguments(self, run):
        self.assertEqual(validate_repo(REPO), REPO)
        for invalid in ("https://github.com/a/b", "a/../b", "a/..", "a/b?x=y", "-a/b", "a/b\n"):
            with self.subTest(repo=invalid), self.assertRaises(ValueError):
                list_issues(invalid)
        for invalid in (0, -1, True, "1"):
            with self.subTest(number=invalid), self.assertRaises(ValueError):
                comments(REPO, invalid)
            with self.subTest(history_number=invalid), self.assertRaises(ValueError):
                history(REPO, invalid)
        run.assert_not_called()

    def test_failures_do_not_return_cli_output(self, run):
        for failure, message in (
            (FileNotFoundError("dado sensível"), "não encontrada"),
            (subprocess.TimeoutExpired(["dado sensível"], 30), "Tempo limite"),
            (subprocess.CalledProcessError(1, ["dado sensível"], stderr="dado sensível"), "Falha"),
        ):
            run.side_effect = failure
            with self.subTest(message=message), self.assertRaisesRegex(GitHubError, message) as error:
                list_issues(REPO)
            self.assertNotIn("dado sensível", str(error.exception))

    def test_invalid_response(self, run):
        for value in ("dado sensível", '[{"message":"dado sensível"}]', "[[{}]]"):
            run.return_value.stdout = value
            with self.subTest(value=value), self.assertRaisesRegex(GitHubError, "Resposta inválida"):
                list_issues(REPO)


if __name__ == "__main__":
    unittest.main()
