import os
from pathlib import Path
import re
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from urllib.request import ProxyHandler, build_opener

from unittest.mock import patch

import launch
from launch import from_remote


BOARD = Path(__file__).resolve().parents[1] / "scripts" / "board.sh"
URL = re.compile(r"http://127\.0\.0\.1:\d+/?")
BASH = "/bin/bash"


class RemoteTests(unittest.TestCase):
    def test_github_remote_formats(self):
        for remote in (
            "https://github.com/Org/Repo.git",
            "git@github.com:Org/Repo.git",
            "ssh://git@github.com/Org/Repo.git",
            "ssh://git@github.com:22/Org/Repo.git",
            "https://github.com/Org/Repo",
        ):
            with self.subTest(remote=remote):
                self.assertEqual(from_remote(remote), "Org/Repo")

    def test_rejects_non_github_and_malformed_remotes(self):
        for remote in (
            "https://example.org/Org/Repo.git",
            "git@github.example.org:Org/Repo.git",
            "https://github.com.example.org/Org/Repo",
            "https://github.com/Org",
            "https://github.com/Org/Repo/extra",
            "/local/Org/Repo.git",
        ):
            with self.subTest(remote=remote):
                with self.assertRaises(ValueError):
                    from_remote(remote)


class LauncherTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.cwd = Path(temp.name)
        self.log = self.cwd / "calls"
        self.log.touch()
        (self.cwd / "python3").symlink_to(sys.executable)
        (self.cwd / "dirname").symlink_to(shutil.which("dirname"))
        self.env = dict(os.environ, PATH=str(self.cwd))
        self.env["BOARD_TEST_CALLS"] = str(self.log)
        self.executable("git", 'printf "%s\\n" "git $*" >> "$BOARD_TEST_CALLS"\nexit 1\n')
        self.executable("gh", """printf '%s\\n' "gh $*" >> "$BOARD_TEST_CALLS"
case "$*" in
  'api --help') printf '%s\\n' '--paginate --slurp' ;;
  'api --hostname github.com --method GET repos/Org/First')
    printf '%s\\n' '{"full_name":"Org/First"}' ;;
  'api --hostname github.com --method GET repos/Org/Second')
    printf '%s\\n' '{"full_name":"Org/Second"}' ;;
  *) exit 1 ;;
esac
""")

    def executable(self, name, body):
        path = self.cwd / name
        path.write_text("#!/bin/sh\n" + body, encoding="utf-8")
        path.chmod(0o755)

    def run_cli(self, *args):
        return subprocess.run(
            [BASH, str(BOARD), "--no-browser", *args],
            cwd=self.cwd, env=self.env, capture_output=True, text=True, timeout=10,
        )

    def serve(self, *args):
        # A file lets early startup failures report stderr without blocking on a pipe.
        error = self.cwd / "stderr"
        with error.open("wb") as stderr:
            process = subprocess.Popen(
                [BASH, str(BOARD), "--no-browser", "--port", "0", *args],
                cwd=self.cwd, env=self.env, stdout=subprocess.PIPE, stderr=stderr,
            )
        self.addCleanup(self.stop, process)
        # Bound the full read, including an unterminated line on startup failure.
        output = bytearray()
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            ready, _, _ = select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))
            if not ready:
                break
            chunk = os.read(process.stdout.fileno(), 4096)
            if not chunk:
                break
            output.extend(chunk)
            for line in output.decode(errors="replace").splitlines(keepends=True):
                match = URL.search(line)
                if match and line.endswith("\n"):
                    return match.group()
        self.fail(f"missing server URL in {output!r}: {error.read_text()}")

    @staticmethod
    def stop(process):
        try:
            if process.poll() is None:
                process.terminate()
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)
        finally:
            process.stdout.close()

    def test_demo_serves_loopback_offline(self):
        url = self.serve("--demo")
        opener = build_opener(ProxyHandler({}))
        with opener.open(url, timeout=5) as response:
            self.assertEqual(response.status, 200)
        self.assertEqual(self.log.read_text(), "")

    def test_loopback_startup_does_not_resolve_a_hostname(self):
        with patch("socket.getfqdn", side_effect=AssertionError("unexpected hostname lookup")):
            with launch.bind(0, [], None) as app:
                host, port = app.socket.getsockname()
                self.assertEqual(host, "127.0.0.1")
                self.assertGreater(port, 0)
                self.assertEqual((app.server_name, app.server_port), (host, port))
                self.assertEqual(app.origin, f"http://{host}:{port}")

    def test_automatic_port_uses_another_socket_when_busy(self):
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            busy = listener.getsockname()[1]
            with patch.object(launch, "DEFAULT_PORT", busy), launch.bind(None, [], None) as app:
                self.assertEqual(app.server_address[0], "127.0.0.1")
                self.assertNotEqual(app.server_port, busy)

    def test_browser_uses_actual_listening_url_unless_suppressed(self):
        with patch.object(launch, "BoardServer") as server, patch.object(launch.threading, "Thread") as thread:
            server.return_value.origin = "http://127.0.0.1:49123"
            launch.main(["--demo", "--no-browser"])
            thread.assert_not_called()
            launch.main(["--demo"])
            thread.assert_called_once_with(target=launch.open_browser,
                                           args=("http://127.0.0.1:49123/",), daemon=True)
            thread.return_value.start.assert_called_once()

    def test_canonical_repo_and_cloud_gate_are_scoped(self):
        with patch.object(launch, "capture", return_value="--paginate --slurp"), \
                patch.object(launch.Client, "repository", return_value={"full_name": "Org/First"}):
            self.assertEqual(launch.check_github(["org/first"]), {"org/first": "Org/First"})
            with self.assertRaises(ValueError):
                launch.check_github(["org/other"])
        url = self.serve("--repo", "Org/First", "--repo", "Org/Second",
                         "--cloud-decisions", "org/second", "--decider-id", "11", "--request-bot-id", "22")
        with build_opener(ProxyHandler({})).open(url, timeout=5) as response:
            html = response.read().decode()
        self.assertIn('name="cloud-decisions" content="Org/Second"', html)
        self.assertIn('name="board-repo" content="Org/First,Org/Second"', html)

    def test_repeated_explicit_repos_use_gh_api(self):
        self.serve("--repo", "Org/First", "--repo", "Org/Second")
        calls = self.log.read_text().splitlines()
        self.assertIn("gh api --help", calls)
        self.assertIn("gh api --hostname github.com --method GET repos/Org/First", calls)
        self.assertIn("gh api --hostname github.com --method GET repos/Org/Second", calls)
        self.assertNotIn("gh auth status", calls)

    def test_local_origin_pins_the_authenticated_account_and_can_be_read_only(self):
        self.executable("git", """case "$*" in
  'remote get-url origin') echo 'git@github.com:Org/First.git' ;;
  'rev-parse --show-toplevel') pwd ;;
  *) exit 1 ;;
esac
""")
        self.executable("gh", """case "$*" in
  'api --help') echo '--paginate --slurp' ;;
  'api --hostname github.com --method GET repos/Org/First')
    echo '{"id":8,"full_name":"Org/First"}' ;;
  'api --hostname github.com --method GET repos/Org/Second')
    echo '{"id":9,"full_name":"Org/Second"}' ;;
  'api --hostname github.com --method GET user')
    echo '{"id":10,"login":"person","type":"User"}' ;;
  *) exit 1 ;;
esac
""")
        for args, repo in (
            ([], "Org/First"),
            (["--read-only"], ""),
            (["--repo", "Org/Second"], ""),
            (["--repo", "Org/Second", "--repo", "Org/First"], "Org/First"),
        ):
            with self.subTest(args=args):
                with build_opener(ProxyHandler({})).open(self.serve(*args), timeout=5) as response:
                    html = response.read().decode()
                self.assertIn(f'name="local-repo" content="{repo}"', html)
                login = "person" if repo else ""
                self.assertIn(f'name="local-login" content="{login}"', html)
                self.assertIn('name="cloud-decisions" content=""', html)

    def test_read_only_never_combines_with_cloud(self):
        result = self.run_cli("--repo", "Org/First", "--cloud-decisions", "Org/First",
                              "--decider-id", "10", "--request-bot-id", "20", "--read-only")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.log.read_text(), "")

    def test_missing_repo_explains_how_to_launch(self):
        result = self.run_cli()
        self.assertNotEqual(result.returncode, 0)
        diagnostic = result.stdout + result.stderr
        self.assertIn("--repo", diagnostic)
        self.assertIn("--demo", diagnostic)

    def test_detects_github_repo_from_origin(self):
        self.executable("git", """printf '%s\\n' "git $*" >> "$BOARD_TEST_CALLS"
[ "$*" = 'remote get-url origin' ] || exit 1
printf '%s\\n' 'git@github.com:Org/First.git'
""")
        self.serve()
        calls = self.log.read_text().splitlines()
        self.assertEqual(calls[0], "git remote get-url origin")
        self.assertIn("gh api --hostname github.com --method GET repos/Org/First", calls)

    def test_missing_git_or_gh_is_actionable(self):
        (self.cwd / "git").unlink()
        result = self.run_cli()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--repo", result.stderr)
        self.assertIn("--demo", result.stderr)
        (self.cwd / "gh").unlink()
        result = self.run_cli("--repo", "Org/First")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("GitHub CLI", result.stderr)
        self.assertIn("--demo", result.stderr)

    def test_rejects_gh_without_slurp(self):
        self.executable("gh", """printf '%s\\n' "gh $*" >> "$BOARD_TEST_CALLS"
printf '%s\\n' '--paginate'
""")
        result = self.run_cli("--repo", "Org/First")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--slurp", result.stderr)
        self.assertEqual(self.log.read_text().splitlines(), ["gh api --help"])

    def test_incompatible_modes_and_incomplete_cloud_config_are_rejected(self):
        for args in (
            ("--demo", "--repo", "Org/First"),
            ("--repo", "Org/First", "--cloud", "Org/First", "--decider-id", "2", "--request-bot-id", "3"),
            ("--repo", "Org/First", "--cloud-decisions", "Org/First", "--decider-id", "2", "--request-bot-id", "2"),
            ("--demo", "--port", "70000"),
            ("--cloud-decisions", "Org/First", "--decider-id", "2", "--request-bot-id", "3"),
            ("--repo", "Org/First", "--cloud-decisions", "Org/Second",
             "--decider-id", "2", "--request-bot-id", "3"),
            ("--repo", "Org/First", "--cloud-decisions", "Org/First", "--decider-id", "2"),
            ("--repo", "Org/First", "--cloud-decisions", "Org/First",
             "--decider-id", "0", "--request-bot-id", "3"),
        ):
            with self.subTest(args=args):
                result = self.run_cli(*args)
                self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_occupied_explicit_port_fails(self):
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            port = listener.getsockname()[1]
            result = self.run_cli("--demo", "--port", str(port))
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(URL.search(result.stdout))


if __name__ == "__main__":
    unittest.main()
