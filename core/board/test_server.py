"""HTTP integration tests for the local board, with no GitHub traffic."""

import http.client
import json
import threading
import time
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import Mock, call, patch

import server


REPO = "example/relentless"
OTHER_REPO = "example/other"
DECISION_PATH = "/api/github/8/decision"
DECISION_QUERY = "?repo=example%2Frelentless"


class BoardServerTest(unittest.TestCase):
    def setUp(self):
        self.clock = 100.0
        clock = SimpleNamespace(monotonic=lambda: self.clock)
        self.start_patch(patch.object(server, "time", clock))
        self.list_issues = self.start_patch(patch.object(server.github, "list_issues"))
        self.comments = self.start_patch(patch.object(server.github, "comments"))
        self.gh = self.start_patch(patch.object(server.github.subprocess, "run"))
        self.start_patch(patch.object(server.Handler, "log_message"))

        self.app = server.BoardServer(0, [REPO, OTHER_REPO])
        self.addCleanup(self.app.server_close)
        thread = threading.Thread(
            target=self.app.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True
        )
        thread.start()
        self.addCleanup(thread.join, 2)
        self.addCleanup(self.app.shutdown)
        self.first = self.client()
        self.second = self.client()

    def start_patch(self, patcher):
        self.addCleanup(patcher.stop)
        return patcher.start()

    def client(self):
        client = http.client.HTTPConnection("127.0.0.1", self.app.server_port, timeout=2)
        self.addCleanup(client.close)
        return client

    def request(self, client, path, *, method="GET", payload=None, overrides=None):
        headers = {"Host": self.app.host, "Origin": self.app.origin, "X-Board": self.app.token}
        body = None
        if payload is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(payload)
        for name, value in (overrides or {}).items():
            if value is None:
                headers.pop(name, None)
            else:
                headers[name] = value
        client.request(method, path, body, headers)
        with client.getresponse() as response:
            self.assertEqual(response.getheader("Cache-Control"), "no-store")
            return response.status, json.load(response)

    def test_api_rejects_wrong_origin_host_or_token(self):
        for headers in (
            {"Host": "other.example"},
            {"Origin": "https://other.example"},
            {"X-Board": "wrong"},
            {"X-Board": None},
        ):
            with self.subTest(headers=headers):
                status, body = self.request(self.first, "/api/github", overrides=headers)
                self.assertEqual(status, 403)
                self.assertIn("error", body)
        self.list_issues.assert_not_called()
        self.assertEqual(self.request(self.first, "/api/demo")[0], 200)

    def test_post_changes_only_demo_and_rejects_stale_versions(self):
        _, initial = self.request(self.first, "/api/demo")
        action = dict(action="move", number=101, state="in-progress", version=initial["version"])
        for path, headers in (
            ("/api/github", {}),
            ("/api/github/101/comments", {}),
            ("/api/demo", {"Origin": None}),
        ):
            with self.subTest(path=path, headers=headers):
                status, _ = self.request(self.first, path, method="POST", payload=action,
                                         overrides=headers)
                self.assertEqual(status, 403)
        _, unchanged = self.request(self.second, "/api/demo")
        self.assertEqual(unchanged["version"], initial["version"])
        self.assertEqual(unchanged["issues"], initial["issues"])

        status, moved = self.request(self.first, "/api/demo", method="POST", payload=action)
        self.assertEqual(status, 200)
        self.assertGreater(moved["version"], initial["version"])
        self.assertEqual(next(row for row in moved["issues"] if row["number"] == 101)["state"],
                         "in-progress")

        stale = dict(action, state="done")
        status, result = self.request(self.second, "/api/demo", method="POST", payload=stale)
        self.assertEqual(status, 409)
        self.assertIn("error", result)
        _, current = self.request(self.first, "/api/demo")
        self.assertEqual(current["version"], moved["version"])
        self.assertEqual(current["issues"], moved["issues"])
        self.list_issues.assert_not_called()
        self.comments.assert_not_called()
        self.gh.assert_not_called()

    def test_demo_polling_shares_automatic_move_between_clients(self):
        _, initial = self.request(self.first, "/api/demo")
        action = dict(action="play", version=initial["version"])
        status, playing = self.request(self.first, "/api/demo", method="POST", payload=action)
        self.assertEqual(status, 200)
        self.assertTrue(playing["running"])

        self.clock = self.app.next_tick
        deadline = time.monotonic() + 2
        while True:
            _, observed = self.request(self.second, "/api/demo")
            if observed["version"] > playing["version"]:
                break
            self.assertLess(time.monotonic(), deadline, "O servidor não avançou a simulação.")
            time.sleep(0.01)

        before = {row["number"]: row["state"] for row in playing["issues"]}
        after = {row["number"]: row["state"] for row in observed["issues"]}
        self.assertEqual(observed["version"], playing["version"] + 1)
        self.assertEqual(
            [(state, after[number]) for number, state in before.items() if after[number] != state],
            [("review", "done")],
        )
        _, same_move = self.request(self.first, "/api/demo")
        self.assertEqual(same_move["version"], observed["version"])
        self.assertEqual(same_move["issues"], observed["issues"])

    def test_mirror_polling_shares_state_change_between_clients(self):
        original = {"number": 8, "state": "todo", "updatedAt": "2026-01-01T00:00:00Z"}
        changed = dict(original, state="review", updatedAt="2026-01-01T00:01:00Z")
        self.list_issues.side_effect = [[original], [changed]]

        status, first = self.request(self.first, "/api/github")
        self.assertEqual(status, 200)
        self.assertEqual(first["issues"], [original])
        self.assertEqual(self.request(self.second, "/api/github"), (200, first))
        self.list_issues.assert_called_once_with(REPO)

        self.clock += server.POLL_SECONDS
        status, second = self.request(self.second, "/api/github")
        self.assertEqual(status, 200)
        self.assertEqual(second["issues"], [changed])
        self.assertEqual(second["version"], first["version"] + 1)
        self.assertEqual(second["events"][0]["state"], "review")
        self.assertEqual(second["events"][0]["number"], 8)
        self.assertEqual(self.request(self.first, "/api/github"), (200, second))
        self.assertEqual(self.list_issues.call_count, 2)
        self.gh.assert_not_called()

    def test_history_is_read_only_and_limited_to_issues_in_the_mirror(self):
        self.list_issues.return_value = [{"number": 9, "state": "done", "updatedAt": "2026-12-25T13:00:00Z"}]
        self.request(self.first, "/api/github")
        history = [{"from": "review", "to": "done", "actor": "reader", "at": "2026-12-25T13:00:00Z"}]
        path = "/api/github/9/history"
        with patch.object(server.github, "history") as read:
            read.side_effect = [history, server.github.GitHubError("Falha simulada.")]
            self.assertEqual(self.request(self.first, "/api/github/8/history")[0], 404)
            self.assertEqual(self.request(self.first, path, method="POST", payload={})[0], 403)
            read.assert_not_called()
            self.assertEqual(self.request(self.first, path), (200, history))
            read.assert_called_once_with(REPO, 9)
            self.assertEqual(self.request(self.first, path)[0], 502)
            self.comments.assert_not_called()

    def test_mirror_preserves_cache_on_error_and_recovers(self):
        issue = {"number": 8, "state": "todo", "updatedAt": "2026-01-01T00:00:00Z"}
        failure = server.github.GitHubError("Falha simulada.")
        self.list_issues.side_effect = [[issue], failure, [issue]]
        note = {"author": "pessoa", "body": "Olá", "at": "2026-01-01T00:00:00Z"}
        self.comments.side_effect = [[note], failure]

        _, initial = self.request(self.first, "/api/github")
        self.assertEqual(self.request(self.first, "/api/github/8/comments"), (200, [note]))
        self.assertEqual(self.request(self.first, "/api/github/8/comments"),
                         (502, {"error": "Falha simulada."}))
        self.assertEqual(self.request(self.first, "/api/github/9/comments")[0], 404)
        self.assertEqual(self.comments.call_count, 2)

        self.clock += server.POLL_SECONDS
        status, cached = self.request(self.second, "/api/github")
        self.assertEqual(status, 200)
        self.assertEqual(cached, dict(initial, error="Falha simulada."))
        self.assertEqual(self.request(self.first, "/api/github?refresh=1"), (200, cached))
        self.assertEqual(self.list_issues.call_count, 2)

        self.clock += server.POLL_SECONDS * 2
        status, recovered = self.request(self.first, "/api/github")
        self.assertEqual(status, 200)
        self.assertEqual(recovered["error"], "")
        self.assertEqual(recovered["issues"], initial["issues"])
        self.assertEqual(recovered["version"], initial["version"])
        self.assertEqual(self.list_issues.call_count, 3)
        self.gh.assert_not_called()

    def test_same_issue_number_uses_the_selected_repository(self):
        first = {"number": 8, "state": "todo", "updatedAt": "2026-01-01T00:00:00Z"}
        second = dict(first, state="review")
        self.list_issues.side_effect = [[first], [second]]
        self.comments.return_value = []
        first_query = "?repo=example%2Frelentless"
        second_query = "?repo=example%2Fother"

        self.assertEqual(self.request(self.first, "/api/github" + first_query)[1]["issues"], [first])
        self.assertEqual(self.request(self.first, "/api/github/8/comments" + second_query)[0], 404)
        self.assertEqual(self.request(self.second, "/api/github" + second_query)[1]["issues"], [second])
        self.assertEqual(self.request(self.second, "/api/github")[1]["issues"], [first])
        self.assertEqual(self.list_issues.call_args_list, [call(REPO), call(OTHER_REPO)])

        with patch.object(server.github, "history", return_value=[]) as history:
            for query in (first_query, second_query):
                self.assertEqual(self.request(self.first, "/api/github/8/comments" + query), (200, []))
                self.assertEqual(self.request(self.first, "/api/github/8/history" + query), (200, []))
            self.assertEqual(history.call_args_list, [call(REPO, 8), call(OTHER_REPO, 8)])
        self.assertEqual(self.comments.call_args_list, [call(REPO, 8), call(OTHER_REPO, 8)])

    def test_repository_refresh_and_error_backoff_are_independent(self):
        issue = {"number": 8, "state": "todo", "updatedAt": "2026-01-01T00:00:00Z"}
        changed = dict(issue, state="done")
        failure = server.github.GitHubError("Falha simulada.")
        self.list_issues.side_effect = [[issue], [issue], failure, [changed]]
        first_path = "/api/github?repo=example%2Frelentless"
        second_path = "/api/github?repo=example%2Fother"
        _, first = self.request(self.first, first_path)
        _, second = self.request(self.second, second_path)

        broken = dict(first, error="Falha simulada.")
        self.assertEqual(self.request(self.first, first_path + "&refresh=1"), (200, broken))
        self.assertEqual(self.request(self.first, first_path + "&refresh=1"), (200, broken))
        self.assertEqual(self.request(self.second, second_path), (200, second))
        _, refreshed = self.request(self.second, second_path + "&refresh=1")
        self.assertEqual(refreshed["issues"], [changed])
        self.assertEqual(refreshed["error"], "")
        self.assertEqual(refreshed["version"], second["version"] + 1)
        self.assertEqual(self.request(self.first, first_path), (200, broken))
        self.assertEqual(self.list_issues.call_args_list, [call(REPO), call(OTHER_REPO)] * 2)

    def test_repository_allowlist_and_query_validation(self):
        for path in ("/api/github", "/api/github/8/comments", "/api/github/8/history"):
            for query, status in (
                ("?repo=example%2Funknown", 404),
                ("?repo=Example%2Frelentless", 404),
                ("?repo=", 400),
                ("?repo=example%2Frelentless&repo=example%2Frelentless", 400),
                ("?repo=example%2Frelentless&%72epo=example%2Fother", 400),
                ("?repo=example%2Frelentless&unknown=1", 400),
                ("?repo=example%2", 400),
                ("?repo=%FF", 400),
                ("?repo", 400),
                ("?", 400),
            ):
                with self.subTest(path=path, query=query):
                    self.assertEqual(self.request(self.first, path + query)[0], status)
        for path in ("/api/github?refresh=0", "/api/github?refresh=1&refresh=1",
                     "/api/github/8/comments?refresh=1", "/api/github/8/history?refresh=1"):
            with self.subTest(path=path):
                self.assertEqual(self.request(self.first, path)[0], 400)
        self.list_issues.assert_not_called()
        self.comments.assert_not_called()
        self.gh.assert_not_called()

    def test_local_confirm_via_http_is_scoped_and_does_not_require_cloud(self):
        from test_cloud_decisions import FakeClient, OWNER, REQUEST_AT

        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        gate = self.app.decisions = server.LocalDecisions(REPO, 90, OWNER, Path(temp.name), lambda: REPO)
        client = gate.client = FakeClient()
        client.repo.update(full_name=REPO, id=90)
        client.issue_row.update(number=8, repository_url=f"https://api.github.com/repos/{REPO}")
        client.event_rows[0]["actor"] = OWNER
        client.comment_rows.clear()
        client.finish_local_decision = Mock()
        gate._notify = Mock()
        self.list_issues.return_value = [dict(number=8, state="blocked", pending=True)]
        self.request(self.first, "/api/github" + DECISION_QUERY)
        self.request(self.second, "/api/github?repo=example%2Fother")
        payload = dict(action="comment", repo=REPO, body="A note", updatedAt=REQUEST_AT)
        self.assertEqual(self.request(self.first, "/api/github/8/comments", method="POST",
                                      payload=payload), (200, {"commented": True}))
        client.finish_local_decision.assert_not_called()
        status, data = self.request(self.first, DECISION_PATH + DECISION_QUERY)
        self.assertEqual(status, 200)
        self.assertTrue(data["unstructured"])
        payload = dict(action="confirm", repo=REPO, choice="custom", body="Wait", ticket=data["ticket"])
        for wrong in (dict(payload, repo=OTHER_REPO), dict(payload, labels="state:done")):
            self.assertEqual(self.request(self.second, DECISION_PATH, method="POST", payload=wrong)[0], 403)
        self.assertEqual(self.request(self.first, DECISION_PATH, method="POST", payload=payload),
                         (200, {"registered": True}))
        self.assertEqual(self.request(self.second, DECISION_PATH, method="POST", payload=payload)[0], 409)
        self.assertEqual(len(client.posts), 2)
        client.finish_local_decision.assert_called_once_with(8, {"human:pending", "state:blocked"})
        self.gh.assert_not_called()

    def test_cloud_decisions_require_opt_in(self):
        self.list_issues.return_value = [{"number": 8, "state": "review"}]
        self.request(self.first, "/api/github" + DECISION_QUERY)
        self.assertEqual(self.request(self.first, DECISION_PATH + DECISION_QUERY)[0], 403)
        payload = dict(action="confirm", repo=REPO, ticket="ticket-8", choice="continue")
        self.assertEqual(self.request(self.first, DECISION_PATH, method="POST", payload=payload)[0], 403)
        self.gh.assert_not_called()

    def test_comment_and_custom_decision_use_distinct_actions(self):
        route = "/api/github/8/comments"
        note = dict(action="comment", repo=REPO, body="Vamos discutir?", updatedAt="2026-01-01T12:00:00Z")
        answer = dict(action="confirm", repo=REPO, ticket="ticket-8", choice="custom", body="Prosseguir.")
        self.assertEqual(self.request(self.first, route, method="POST", payload=note)[0], 403)
        gate = self.app.decisions = Mock(repo=REPO)
        self.assertEqual(self.request(self.first, route, method="POST", payload=note)[0], 404)
        self.list_issues.return_value = [dict(number=8, state="blocked", pending=True)]
        self.request(self.first, "/api/github" + DECISION_QUERY)
        for endpoint, payload in ((route, answer), (DECISION_PATH, note), (route, dict(note, choice="1")),
                                  (route, dict(note, repo=OTHER_REPO)), (route, dict(note, body=123)),
                                  (DECISION_PATH, dict(answer, choice="2"))):
            with self.subTest(endpoint=endpoint, payload=payload):
                self.assertEqual(self.request(self.first, endpoint, method="POST", payload=payload)[0], 403)
        for header in ("X-Board", "Origin"):
            self.assertEqual(self.request(self.first, route, method="POST", payload=note,
                                          overrides={header: None})[0], 403)
        gate.comment.assert_not_called()
        gate.confirm.assert_not_called()
        gate.comment.return_value = {"commented": True}
        self.assertEqual(self.request(self.first, route, method="POST", payload=note),
                         (200, {"commented": True}))
        gate.comment.assert_called_once_with(8, note["updatedAt"], note["body"])
        gate.confirm.assert_not_called()
        gate.confirm.return_value = {"registered": True}
        self.assertEqual(self.request(self.first, DECISION_PATH, method="POST", payload=answer),
                         (200, {"registered": True}))
        gate.confirm.assert_called_once_with(8, "ticket-8", "custom", body=answer["body"])
        gate.comment.assert_called_once()
        self.gh.assert_not_called()

    def test_cloud_decisions_are_scoped_to_one_explicit_repository(self):
        gate = self.app.decisions = Mock(repo=REPO)
        self.list_issues.return_value = [{"number": 8, "state": "review"}]
        other_query = "?repo=example%2Fother"
        for query in (DECISION_QUERY, other_query):
            self.request(self.first, "/api/github" + query)
        for query in ("", other_query):
            with self.subTest(query=query):
                self.assertEqual(self.request(self.first, DECISION_PATH + query)[0], 403)
        self.assertEqual(self.request(self.first, "/api/github/9/decision" + DECISION_QUERY)[0], 404)
        payload = dict(action="confirm", repo=OTHER_REPO, ticket="ticket-8", choice="continue")
        self.assertEqual(self.request(self.first, DECISION_PATH, method="POST", payload=payload)[0], 403)
        gate.prepare.assert_not_called()
        gate.confirm.assert_not_called()
        self.gh.assert_not_called()

    def test_cloud_confirmation_rejects_invalid_headers_and_payloads(self):
        gate = self.app.decisions = Mock(repo=REPO)
        payload = dict(action="confirm", repo=REPO, ticket="ticket-8", choice="continue")
        for headers in ({"Origin": "https://other.example"}, {"Origin": None},
                        {"X-Board": "wrong"}, {"X-Board": None}):
            with self.subTest(headers=headers):
                status, _ = self.request(self.first, DECISION_PATH, method="POST",
                                         payload=payload, overrides=headers)
                self.assertEqual(status, 403)
        for invalid, expected in (
            (dict(payload, choice=1), 403),
            (dict(payload, choice=""), 403),
            (dict(payload, body="Comentário livre"), 403),
            ("Comentário livre", 400),
        ):
            with self.subTest(payload=invalid):
                status, _ = self.request(self.first, DECISION_PATH, method="POST", payload=invalid)
                self.assertEqual(status, expected)
        gate.confirm.assert_not_called()
        self.gh.assert_not_called()

    def test_cloud_decision_prepares_and_confirms_with_ticket(self):
        gate = self.app.decisions = Mock(repo=REPO)
        self.list_issues.return_value = [{"number": 8, "state": "review"}]
        self.request(self.first, "/api/github" + DECISION_QUERY)
        prepared = {"ticket": "ticket-8", "options": [{"key": "continue", "title": "Continuar"}]}
        gate.prepare.return_value = prepared
        status, result = self.request(self.first, DECISION_PATH + DECISION_QUERY)
        self.assertEqual((status, result), (200, prepared))
        gate.prepare.assert_called_once_with(8)

        confirmed = {"confirmed": True}
        gate.confirm.return_value = confirmed
        payload = dict(action="confirm", repo=REPO, ticket=result["ticket"], choice="continue")
        self.assertEqual(self.request(self.first, DECISION_PATH, method="POST", payload=payload),
                         (200, confirmed))
        gate.confirm.assert_called_once_with(8, "ticket-8", "continue")
        self.gh.assert_not_called()

    def test_cloud_decision_endpoints_return_conflict_and_github_failure(self):
        gate = self.app.decisions = Mock(repo=REPO)
        self.list_issues.return_value = [{"number": 8, "state": "review"}]
        self.request(self.first, "/api/github" + DECISION_QUERY)
        payload = dict(action="confirm", repo=REPO, ticket="ticket-8", choice="continue")
        for error, expected in ((server.DecisionError("Solicitação expirada."), 409),
                                (server.github.GitHubError("GitHub indisponível."), 502)):
            with self.subTest(error=error):
                gate.prepare.side_effect = error
                gate.confirm.side_effect = error
                response = (expected, {"error": str(error)})
                self.assertEqual(self.request(self.first, DECISION_PATH + DECISION_QUERY), response)
                self.assertEqual(self.request(self.first, DECISION_PATH, method="POST", payload=payload),
                                 response)
        self.gh.assert_not_called()

    def test_html_includes_allowed_repositories_without_fetching_issues(self):
        self.first.request("GET", "/")
        with self.first.getresponse() as response:
            self.assertEqual(response.status, 200)
            self.assertIn(f'content="{REPO},{OTHER_REPO}"'.encode(), response.read())
        self.list_issues.assert_not_called()

    def test_single_repository_constructor(self):
        with server.BoardServer(0, REPO) as app:
            self.assertEqual(list(app.mirrors), [REPO])
            self.assertEqual(app.default_repo, REPO)


if __name__ == "__main__":
    unittest.main()
