from collections import Counter
import unittest

from simulation import Simulation


class SimulationTests(unittest.TestCase):
    def setUp(self):
        self.sim = Simulation()

    def issue(self, number):
        return next(item for item in self.sim.snapshot()["issues"] if item["number"] == number)

    def test_seed_and_snapshot_isolation(self):
        snapshot = self.sim.snapshot()
        self.assertEqual(
            Counter(issue["state"] for issue in snapshot["issues"]),
            {"todo": 3, "in-progress": 3, "review": 2, "blocked": 2, "done": 3},
        )
        snapshot["issues"][0]["labels"].clear()
        snapshot["events"].clear()
        self.assertIn("state:todo", self.issue(101)["labels"])
        self.assertTrue(self.sim.snapshot()["events"])

    def test_pending_issue_requires_decision(self):
        before = self.sim.snapshot()
        with self.assertRaisesRegex(ValueError, "decisão"):
            self.sim.apply({"action": "move", "number": 109, "state": "done"})
        self.assertEqual(self.sim.snapshot(), before)

        self.sim.apply({"action": "decide", "number": 109, "choice": 0})
        issue = self.issue(109)
        self.assertEqual(issue["state"], "in-progress")
        self.assertFalse(issue["pending"])
        self.assertIn("human:decided", issue["labels"])
        self.assertNotIn("human:pending", issue["labels"])
        self.assertEqual(issue["commentCount"], 1)
        self.assertIn(issue["options"][0], issue["comments"][0]["body"])
        self.assertEqual(issue["history"][-1], {"from": "blocked", "to": "in-progress",
                                               "actor": "Você", "at": issue["updatedAt"]})

    def test_custom_decision_advances_pending_issue_and_records_answer(self):
        before = self.sim.snapshot()["version"]
        answer = "Ordenar por prioridade e depois por data."
        self.sim.apply({
            "action": "decide", "number": 109, "choice": "custom",
            "body": f"  {answer}  ", "version": before,
        })

        issue = self.issue(109)
        self.assertFalse(issue["pending"])
        self.assertEqual(issue["state"], "in-progress")
        self.assertEqual(issue["labels"], ["state:in-progress", "investigation", "human:decided"])
        self.assertEqual(issue["commentCount"], 1)
        self.assertEqual(issue["comments"], [
            {"author": "Você", "body": f"Decisão: {answer}", "at": issue["updatedAt"]},
        ])
        snapshot = self.sim.snapshot()
        self.assertEqual(snapshot["version"], before + 1)
        self.assertEqual(snapshot["events"][0]["text"], f"Você decidiu em #109: {answer}")

        with self.assertRaisesRegex(ValueError, "não aguarda"):
            self.sim.apply({"action": "decide", "number": 109, "choice": "custom", "body": answer})
        self.assertEqual(self.sim.snapshot(), snapshot)

    def test_custom_decision_accepts_4000_characters(self):
        answer = "á" * 4000
        self.sim.apply({"action": "decide", "number": 110, "choice": "custom", "body": answer})
        self.assertEqual(self.issue(110)["comments"][0]["body"], f"Decisão: {answer}")

    def test_custom_decision_rejects_invalid_body_without_mutation(self):
        before = self.sim.snapshot()
        for body in ("", " ", None, True, [], 42, "a" * 4001, " " + "a" * 4000,
                     "texto\r", "tex\x00to", "texto\u0085"):
            with self.subTest(body=repr(body)[:30]), self.assertRaises(ValueError):
                self.sim.apply({"action": "decide", "number": 110, "choice": "custom", "body": body})
            self.assertEqual(self.sim.snapshot(), before)

    def test_regular_comment_leaves_decision_pending(self):
        original = self.issue(109)
        body = "Decisão: Mais recentes primeiro"
        self.sim.apply({"action": "comment", "number": 109, "body": body})

        issue = self.issue(109)
        self.assertTrue(issue["pending"])
        self.assertEqual(issue["labels"], original["labels"])
        self.assertEqual(issue["state"], "blocked")
        self.assertEqual(issue["history"], original["history"])
        self.assertEqual(issue["commentCount"], 1)
        self.assertEqual(issue["comments"][0]["body"], body)
        with self.assertRaisesRegex(ValueError, "decisão"):
            self.sim.apply({"action": "move", "number": 109, "state": "done"})

    def test_history_preserves_rework_and_excludes_non_moves(self):
        self.sim.apply({"action": "create", "title": "Histórico"})
        original = self.issue(114)["history"]
        self.assertEqual(original[0]["actor"], "Você")
        self.assertIsNone(original[0]["from"])
        self.sim.apply({"action": "comment", "number": 114, "body": "Teste"})
        self.sim.apply({"action": "move", "number": 114, "state": "todo"})
        self.assertEqual(self.issue(114)["history"], original)
        for stage in ("in-progress", "review", "in-progress"):
            self.sim.apply({"action": "move", "number": 114, "state": stage})
        history = self.issue(114)["history"]
        self.assertEqual([(h["from"], h["to"]) for h in history[1:]], [
            ("todo", "in-progress"), ("in-progress", "review"), ("review", "in-progress")])
        self.assertEqual(history[-1]["at"], self.issue(114)["updatedAt"])

    def test_create_comment_move_and_reset(self):
        self.sim.apply({
            "action": "create", "title": " Nova melhoria ", "body": "Detalhes",
            "milestone": "Painel local", "type": "enhancement",
        })
        self.assertEqual(self.issue(114)["title"], "Nova melhoria")

        self.sim.apply({"action": "comment", "number": 114, "body": "Detalhe extra"})
        self.sim.apply({"action": "move", "number": 114, "state": "review"})
        issue = self.issue(114)
        self.assertEqual(issue["labels"], ["state:review", "enhancement"])
        self.assertEqual(issue["commentCount"], 1)

        before = self.sim.snapshot()["version"]
        self.sim.apply({"action": "reset"})
        after = self.sim.snapshot()
        self.assertEqual(after["version"], before + 1)
        self.assertEqual(len(after["issues"]), 13)
        self.assertFalse(after["running"])

    def test_play_stops_and_keeps_pending_issues(self):
        pending = [self.issue(109), self.issue(110)]
        self.sim.apply({"action": "play"})
        for _ in range(6):
            self.sim.tick()
        snapshot = self.sim.snapshot()
        self.assertFalse(snapshot["running"])
        self.assertEqual(snapshot["version"], 7)
        self.assertEqual([self.issue(109), self.issue(110)], pending)
        for issue in snapshot["issues"]:
            self.assertEqual(issue["history"][-1]["to"], issue["state"])
            self.assertEqual(issue["history"][-1]["at"], issue["updatedAt"])
        self.assertEqual([e["actor"] for e in self.issue(104)["history"]],
                         ["Planejador", "Implementador", "QA", "Revisor"])
        self.sim.tick()
        self.assertEqual(self.sim.snapshot(), snapshot)

    def test_pause(self):
        self.sim.apply({"action": "play"})
        self.sim.apply({"action": "pause"})
        snapshot = self.sim.snapshot()
        self.sim.tick()
        self.assertEqual(self.sim.snapshot(), snapshot)

    def test_invalid_payloads_do_not_change_state(self):
        before = self.sim.snapshot()
        for payload in (
            [], {}, {"action": "move", "number": True, "state": "review"},
            {"action": "move", "number": 101, "state": []},
            {"action": "comment", "number": 101, "body": "  "},
            {"action": "decide", "number": 109, "choice": False},
            {"action": "decide", "number": 109, "choice": 2},
            {"action": "create", "title": "a" * 121},
            {"action": "create", "title": "Uma issue", "type": "inválido"},
        ):
            with self.subTest(payload=payload), self.assertRaises(ValueError):
                self.sim.apply(payload)
        self.assertEqual(self.sim.snapshot(), before)


if __name__ == "__main__":
    unittest.main()
