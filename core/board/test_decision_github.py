import json
import subprocess
import unittest
from unittest.mock import patch

from decision_github import Client
from github_source import GitHubError


class ClientTests(unittest.TestCase):
    def setUp(self):
        self.client = Client("Owner/repo")
        patcher = patch("decision_github.subprocess.run")
        self.run_gh = patcher.start()
        self.addCleanup(patcher.stop)

    def respond(self, value):
        self.run_gh.return_value.stdout = json.dumps(value)

    def check_command(self, *args):
        command, = self.run_gh.call_args.args
        self.assertEqual(command, ["gh", "api", "--hostname", "github.com", *args])
        options = self.run_gh.call_args.kwargs
        self.assertEqual(options["timeout"], 20)
        self.assertFalse(options["shell"])
        self.assertTrue(options["check"])
        self.assertEqual(options["stderr"], subprocess.DEVNULL)
        self.assertEqual(options["env"]["GH_PROMPT_DISABLED"], "1")
        self.assertEqual(options["env"]["GH_PAGER"], "cat")
        return options

    def test_raw_objects(self):
        for read, endpoint in (
            (self.client.user, "user"),
            (self.client.repository, "repos/Owner/repo"),
            (lambda: self.client.issue(12), "repos/Owner/repo/issues/12"),
        ):
            with self.subTest(endpoint=endpoint):
                row = {"id": 42, "user": {"login": "mar"}}
                self.respond(row)
                self.assertEqual(read(), row)
                options = self.check_command("--method", "GET", endpoint)
                self.assertEqual(options["stdin"], subprocess.DEVNULL)
                self.assertNotIn("input", options)

    def test_pagination_preserves_records(self):
        for read, resource in ((self.client.events, "events"), (self.client.comments, "comments")):
            with self.subTest(resource=resource):
                first = {"id": 1, "actor": {"id": 2}, "created_at": "2025-01-01T00:00:00Z"}
                second = {"id": 2, "user": {"id": 3}, "body": "decisão"}
                self.respond([[first], [], [second]])
                self.assertEqual(read(12), [first, second])
                self.check_command(
                    "--method", "GET", "--paginate", "--slurp",
                    f"repos/Owner/repo/issues/12/{resource}?per_page=100",
                )

    def test_comment_json_goes_through_stdin(self):
        body = 'Decisão "aceita"\n--method DELETE'
        row = {"id": 1, "body": body}
        self.respond(row)
        self.assertEqual(self.client.post_comment(12, body), row)
        options = self.check_command(
            "--method", "POST", "--input", "-", "repos/Owner/repo/issues/12/comments",
        )
        self.assertEqual(json.loads(options["input"]), {"body": body})
        self.assertNotIn("stdin", options)
        self.run_gh.assert_called_once()

    def test_label_post_only_adds_human_decided(self):
        labels = [{"name": "human:pending"}, {"name": "state:blocked"}, {"name": "human:decided"}]
        self.respond(labels)
        self.assertEqual(self.client.mark_decided(12), labels)
        options = self.check_command(
            "--method", "POST", "--input", "-", "repos/Owner/repo/issues/12/labels",
        )
        self.assertEqual(json.loads(options["input"]), {"labels": ["human:decided"]})
        self.run_gh.assert_called_once()

    def test_local_transition_sets_both_labels_preserving_other_labels(self):
        expected = ["accessibility", "human:decided", "state:todo"]
        rows = [{"name": label} for label in expected]
        self.respond(rows)
        for state in ("state:blocked", "state:review"):
            before = {"accessibility", "human:pending", state}
            self.assertEqual(self.client.finish_local_decision(12, before), rows)
            options = self.check_command("--method", "PUT", "--input", "-", "repos/Owner/repo/issues/12/labels")
            self.assertEqual(json.loads(options["input"]), {"labels": expected})
        self.respond([{"name": "state:todo"}])
        with self.assertRaises(GitHubError):
            self.client.finish_local_decision(12, before)
        self.run_gh.reset_mock()
        for labels in ({"human:pending"}, {"state:blocked"}, {"human:pending", "state:done"},
                       {"human:pending", "state:review", "human:decided"}):
            with self.assertRaises(GitHubError):
                self.client.finish_local_decision(12, labels)
        self.run_gh.assert_not_called()

    def test_invalid_paths_do_not_reach_gh(self):
        with self.assertRaises(ValueError):
            Client("Owner/..")
        for value in (True, 0, -1, "12", "12/comments", 2.5):
            with self.subTest(value=value):
                for read_or_write in (
                    self.client.issue, self.client.comments, self.client.events,
                    self.client.mark_decided, lambda number: self.client.post_comment(number, "body"),
                ):
                    with self.assertRaisesRegex(ValueError, "Número da issue inválido"):
                        read_or_write(value)
        self.run_gh.assert_not_called()

    def test_invalid_response_shapes(self):
        for call, response in (
            (self.client.user, []),
            (lambda: self.client.comments(12), [{"id": 1}]),
            (lambda: self.client.events(12), [[None]]),
            (lambda: self.client.mark_decided(12), {}),
        ):
            with self.subTest(response=response):
                self.respond(response)
                with self.assertRaisesRegex(GitHubError, "Resposta inválida do GitHub"):
                    call()
        self.run_gh.return_value.stdout = "<html>"
        with self.assertRaisesRegex(GitHubError, "Resposta inválida do GitHub"):
            self.client.user()

    def test_gh_failures_are_sanitized_and_not_retried(self):
        for error in (
            FileNotFoundError("segredo"),
            OSError("segredo"),
            subprocess.TimeoutExpired("gh", 20, output="segredo"),
            subprocess.CalledProcessError(1, "gh", stderr="segredo"),
        ):
            with self.subTest(error=type(error)):
                self.run_gh.reset_mock()
                self.run_gh.side_effect = error
                with self.assertRaises(GitHubError) as caught:
                    self.client.post_comment(12, "decisão")
                self.assertNotIn("segredo", str(caught.exception))
                self.assertTrue(caught.exception.__suppress_context__)
                self.run_gh.assert_called_once()

    def test_rate_limit_does_not_expose_upstream_message(self):
        self.run_gh.side_effect = subprocess.CalledProcessError(
            1, "gh", output='{"message":"API rate limit exceeded for user ID 10"}')
        with self.assertRaisesRegex(GitHubError, "Limite de consultas") as caught:
            self.client.user()
        self.assertNotIn("user ID", str(caught.exception))


if __name__ == "__main__":
    unittest.main()
