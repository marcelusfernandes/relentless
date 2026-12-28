"""Exercise the installed hook contract offline against temporary Git repositories."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

import board_events as events

ROOT = Path(__file__).resolve().parents[2]
HOOK = ROOT / "hooks/scripts/board-activity.sh"


class BoardEventsTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cwd = self.root / "my project"
        env = patch.dict(os.environ, {
            "TMPDIR": str(self.root), "RELENTLESS_ROLE": "", "CODEX_THREAD_ROLE": "",
            "CLAUDE_AGENT": "", "AGENT_NAME": "",
        })
        env.start()
        self.addCleanup(env.stop)
        subprocess.run(["git", "init", "-q", self.cwd], check=True)
        subprocess.run(["git", "remote", "add", "origin", "git@github.com:Org/App.git"], cwd=self.cwd, check=True)

    def hook(self, event="UserPromptSubmit", **kwargs):
        payload = dict(hook_event_name=event, cwd=str(self.cwd), tool_name="Bash")
        payload.update(kwargs)
        result = subprocess.run(["/bin/bash", HOOK], cwd=self.root, check=True, text=True,
                                capture_output=True, input=json.dumps(payload), timeout=5)
        self.assertEqual(result.stderr, "")
        return json.loads(result.stdout) if result.stdout else None

    def test_registered_alongside_existing_hooks_and_no_notice_by_default(self):
        hooks = json.loads((ROOT / "hooks/hooks.json").read_text())["hooks"]
        self.assertTrue(any("userprompt-" in hook["command"]
                            for group in hooks["UserPromptSubmit"] for hook in group["hooks"]))
        for event in ("PostToolUse", "UserPromptSubmit"):
            self.assertIn("board-activity.sh", str(hooks[event]))
            self.assertIsNone(self.hook(event))
        self.assertFalse(list(self.root.glob("relentless-board-*")))

    def test_codex_project_hook_for_clients_without_bundled_hooks(self):
        template = ROOT / "core/templates/codex"
        hooks = json.loads((template / "hooks.json").read_text())["hooks"]
        for i, event in enumerate(("UserPromptSubmit", "PostToolUse")):
            self.assertIn("board-activity", str(hooks[event]))
            events.record("org/app", 135, "comment", 99 + i)
            payload = dict(hook_event_name=event, cwd=str(self.cwd), tool_name="Bash")
            result = subprocess.run(["bash", template / "codex-hook.sh", "board-activity"],
                                    cwd=self.cwd, input=json.dumps(payload), check=True,
                                    env={**os.environ, "RELENTLESS_ROOT": str(ROOT)},
                                    capture_output=True, text=True, timeout=5)
            self.assertIn("#135", json.loads(result.stdout)["systemMessage"])
            self.assertIsNone(self.hook(event))

    def test_github_identity_deduplication_and_minimal_context(self):
        for _ in range(2):
            events.record("org/app", 135, "comment", 99)
        events.record("org/app", 137, "decision", 101)
        events.record("org/app2", 14, "decision", 555)
        cache = events._cache()
        self.assertEqual(cache.stat().st_mode & 0o777, 0o700)
        self.assertEqual(len(list(cache.iterdir())), 3)
        for path in cache.iterdir():
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(path.read_bytes(), b"")
        result = self.hook(prompt="DO NOT ECHO")
        self.assertIn("#135 (comentário)", result["systemMessage"])
        self.assertIn("#137 (decisão)", result["systemMessage"])
        self.assertEqual(result["hookSpecificOutput"]["hookEventName"], "UserPromptSubmit")
        context = result["hookSpecificOutput"]["additionalContext"]
        self.assertEqual(context.count("https://github.com/Org/App/issues/135#issuecomment-99"), 1)
        self.assertIn("issues/137#issuecomment-101", context)
        self.assertNotIn("555", str(result))
        self.assertNotIn("DO NOT ECHO", str(result))
        events.record("Org/App", 137, "decision", 101)
        self.assertIsNone(self.hook())
        subprocess.run(["git", "remote", "set-url", "origin", "https://github.com/org/app2"], cwd=self.cwd, check=True)
        self.assertIn("issues/14#issuecomment-555", str(self.hook("PostToolUse")))

    def test_no_consumption_by_workers_unrelated_hooks_or_other_directories(self):
        events.record("org/app", 8, "comment", 200)
        for payload in ({"agent_type": "reviewer"}, {"agent_id": "child"}, {"event": "SessionStart"},
                        {"event": "PostToolUse", "tool_name": "Edit"}, {"cwd": str(self.root)}):
            self.assertIsNone(self.hook(**payload))
        with patch.dict(os.environ, RELENTLESS_ROLE="orchestrator", CLAUDE_AGENT="reviewer"):
            self.assertIsNone(self.hook())
        with patch.dict(os.environ, RELENTLESS_ROLE="implementer"):
            self.assertIsNone(self.hook())
        with patch.dict(os.environ, RELENTLESS_ROLE="orchestrator"):
            self.assertEqual(self.hook("PostToolUse")["hookSpecificOutput"]["hookEventName"], "PostToolUse")

    def test_concurrent_hooks_deliver_once(self):
        events.record("org/app", 8, "decision", 250)
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(self.hook, ["UserPromptSubmit", "PostToolUse"] * 2))
        self.assertEqual(sum(bool(result) for result in results), 1)

    def test_expiry_invalid_input_and_batching(self):
        for data in (("org/app\n!bad", 8, "decision", 2), ("org/app", False, "decision", 2),
                     ("org/app", 8, "decision\n!bad", 3), ("org/app", 8, "comment", -1)):
            with patch("sys.stderr"):
                events.record(*data)
        self.assertIsNone(self.hook())
        events.record("org/app", 8, "decision", 10)
        old = time.time() - events.TTL - 5
        path = next(events._cache().iterdir())
        os.utime(path, (old, old))
        self.assertIsNone(self.hook())
        self.assertFalse(path.exists())
        for number in range(1, 7):
            events.record("org/app", number, "comment", number)
        self.assertEqual(str(self.hook()).count("#issuecomment-"), 5)
        self.assertEqual(str(self.hook()).count("#issuecomment-"), 1)

    def test_untrusted_cache_does_not_redirect_or_fail_publication(self):
        cache = events._cache(create=True)
        cache.rmdir()
        cache.symlink_to(self.cwd)
        with patch("sys.stderr") as stderr:
            events.record("org/app", 1, "comment", 1)
            stderr.write.assert_called()
        self.assertEqual([entry.name for entry in self.cwd.iterdir()], [".git"])
        cache.unlink()
        cache.mkdir(mode=0o700)
        cache.chmod(0o755)
        with patch("sys.stderr"):
            events.record("org/app", 1, "comment", 1)
        self.assertFalse(list(cache.iterdir()))


if __name__ == "__main__":
    unittest.main()
