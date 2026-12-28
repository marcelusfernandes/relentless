"""Relentless local board. One local process, two independent sources."""
import json
import re
import secrets
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from socketserver import TCPServer
from urllib.parse import parse_qsl

import github_source as github
from board_writes import DecisionError
from local_decisions import LocalDecisions
from simulation import Simulation

ROOT = Path(__file__).resolve().parent
ASSETS = {"/": ("index.html", "text/html"), "/app.js": ("app.js", "text/javascript"),
          "/stage_time.mjs": ("stage_time.mjs", "text/javascript"),
          "/markdown.mjs": ("markdown.mjs", "text/javascript"),
          "/vendor/marked.esm.js": ("vendor/marked.esm.js", "text/javascript"),
          "/vendor/purify.es.mjs": ("vendor/purify.es.mjs", "text/javascript"),
          "/board.css": ("board.css", "text/css"), "/mark.svg": ("mark.svg", "image/svg+xml")}
POLL_SECONDS = 20


def now():
    return datetime.now(timezone.utc).isoformat()


class Mirror:
    """Share a single throttled GitHub refresh across all tabs, retaining good data on error."""

    def __init__(self, repo):
        self.repo = repo
        self.lock = threading.Lock()
        self.next_fetch = 0
        self.failures = 0
        self.data = dict(issues=[], events=[], running=False, version=0, syncedAt=None, error="")

    def read(self, force=False):
        with self.lock:
            if time.monotonic() >= self.next_fetch or (force and not self.failures):
                try:
                    rows = github.list_issues(self.repo)
                    by_number = {row["number"]: row for row in self.data["issues"]}
                    events = self.data["events"].copy()
                    if self.data["syncedAt"]:
                        for row in rows:
                            num = row["number"]
                            old = by_number.get(num)
                            if not old or old["updatedAt"] != row["updatedAt"] or old["state"] != row["state"]:
                                events.insert(0, dict(number=num, at=row["updatedAt"],
                                                      text=f"GitHub atualizou #{num}", state=row["state"]))
                    if rows != self.data["issues"]:
                        self.data["version"] += 1
                    self.data.update(issues=rows, events=events[:80], syncedAt=now(), error="")
                    self.failures = 0
                except github.GitHubError as exc:
                    self.data["error"] = str(exc)
                    self.failures = min(4, self.failures + 1)
                self.next_fetch = time.monotonic() + POLL_SECONDS * (2 ** self.failures)
            return self.data.copy()


class BoardServer(ThreadingHTTPServer):
    def server_bind(self):
        # HTTPServer normally reverse-resolves the host before serving. Our
        # numeric loopback URL must be available even when DNS is unresponsive.
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def __init__(self, port, repo=None, decisions=None):
        self.sim = Simulation()
        self.lock = threading.Lock()
        self.token = secrets.token_urlsafe(32)
        repos = [repo] if isinstance(repo, str) else repo or []
        self.mirrors = {
            name: Mirror(name)
            for name in dict.fromkeys(github.validate_repo(name) for name in repos)
        }
        self.default_repo = next(iter(self.mirrors), None)
        if decisions and decisions.repo not in self.mirrors:
            raise ValueError("O repositório de decisões precisa estar na lista de leitura.")
        self.decisions = decisions
        super().__init__(("127.0.0.1", port), Handler)
        self.host = "127.0.0.1:%d" % self.server_port
        self.origin = "http://" + self.host
        self.next_tick = 0

    def service_actions(self):
        with self.lock:
            if self.next_tick and time.monotonic() >= self.next_tick:
                self.sim.tick()
                self.next_tick = time.monotonic() + 6 if self.sim.snapshot()["running"] else 0

    def simulation(self, action=None):
        with self.lock:
            if action is not None:
                if type(action.get("version")) is not int or action["version"] != self.sim.version:
                    return 409, {"error": "O quadro mudou. Confira a issue e tente de novo."}
                self.sim.apply(action)
                if action["action"] == "play":
                    self.next_tick = time.monotonic() + 6
                elif action["action"] in ("pause", "reset"):
                    self.next_tick = 0
            return 200, dict(self.sim.snapshot(), syncedAt=now(), error="")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        if len(args) >= 2 and str(args[1]) != "200":
            super().log_message(fmt, *args)

    def reply(self, status, data, mime="application/json"):
        raw = data if isinstance(data, bytes) else json.dumps(data, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; "
                         "object-src 'none'; base-uri 'none'; form-action 'none'")
        self.end_headers()
        try:
            self.wfile.write(raw)
        except (BrokenPipeError, ConnectionResetError):
            return  # A tab switched sources or closed during an upstream request.

    def allowed(self, api=True):
        if (self.headers.get("Host") != self.server.host or
                self.headers.get("Origin", self.server.origin) != self.server.origin or
                (api and self.headers.get("X-Board") != self.server.token)):
            self.reply(403, {"error": "Acesso recusado. Recarregue a página local."})
            return False
        return True

    def do_GET(self):
        server = self.server
        if not self.allowed(self.path not in ASSETS):
            return
        if self.path in ASSETS:
            asset, mime = ASSETS[self.path]
            content = (ROOT / asset).read_bytes()
            if self.path == "/":
                repos = ",".join(server.mirrors)
                content = content.replace(b"__TOKEN__", server.token.encode()).replace(b"__REPO__", repos.encode())
                gate = server.decisions
                local = isinstance(gate, LocalDecisions)
                content = content.replace(b"__CLOUD__", gate.repo.encode() if gate and not local else b"")
                content = content.replace(b"__LOCAL_REPO__", gate.repo.encode() if local else b"")
                content = content.replace(b"__LOCAL_LOGIN__", gate.login.encode() if local else b"")
            return self.reply(200, content, mime)
        if self.path == "/api/demo":
            return self.reply(*server.simulation())
        path, separator, query = self.path.partition("?")
        match = re.fullmatch(r"/api/github/([1-9][0-9]{0,12})/(comments|history|decision)", path)
        if path == "/api/github" or match:
            try:
                pairs = parse_qsl(query, strict_parsing=True, keep_blank_values=True,
                                  errors="strict", max_num_fields=2) if separator else []
                params = dict(pairs)
                allowed = {"repo"} if match else {"repo", "refresh"}
                if ((separator and not query) or len(params) != len(pairs) or
                        params.keys() - allowed or params.get("refresh", "1") != "1"):
                    raise ValueError
                repo = github.validate_repo(params["repo"]) if "repo" in params else server.default_repo
            except ValueError:
                return self.reply(400, {"error": "Parâmetros inválidos."})
            mirror = server.mirrors.get(repo)
            if mirror:
                if not match:
                    return self.reply(200, mirror.read("refresh" in params))
                number = int(match[1])
                if any(i["number"] == number for i in mirror.data["issues"]):
                    try:
                        if match[2] == "decision":
                            if not server.decisions or params.get("repo") != server.decisions.repo:
                                return self.reply(403, {"error": "Decisões desativadas neste projeto."})
                            return self.reply(200, server.decisions.prepare(number))
                        read = github.history if match[2] == "history" else github.comments
                        return self.reply(200, read(mirror.repo, number))
                    except DecisionError as exc:
                        return self.reply(409, {"error": str(exc)})
                    except github.GitHubError as exc:
                        return self.reply(502, {"error": str(exc)})
        self.reply(404, {"error": "Recurso indisponível."})

    def do_POST(self):
        if not self.allowed():
            return
        gate = self.server.decisions
        match = re.fullmatch(r"/api/github/([1-9][0-9]{0,12})/(decision|comments)", self.path)
        if (self.headers.get("Origin") != self.server.origin or
                (self.path != "/api/demo" and not (match and gate))):
            return self.reply(403, {"error": "Ação indisponível."})
        if self.headers.get_content_type() != "application/json":
            return self.reply(415, {"error": "Envie JSON."})
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 32768:
                raise ValueError
            payload = json.loads(self.rfile.read(length).decode("utf-8"))
            if not isinstance(payload, dict) or not isinstance(payload.get("action"), str):
                raise ValueError
        except (ValueError, RecursionError):
            return self.reply(400, {"error": "Pedido inválido ou muito longo."})
        if match:
            if (not all(isinstance(v, str) and v for v in payload.values()) or
                    payload.get("repo") != gate.repo):
                return self.reply(403, {"error": "Publicação inválida."})
            number = int(match[1])
            try:
                if match[2] == "comments":
                    if (set(payload) != {"action", "repo", "body", "updatedAt"} or
                            payload["action"] != "comment"):
                        return self.reply(403, {"error": "Comentário inválido."})
                    mirror = self.server.mirrors[gate.repo]
                    if not any(row["number"] == number for row in mirror.data["issues"]):
                        return self.reply(404, {"error": "Issue indisponível."})
                    result = gate.comment(number, payload["updatedAt"], payload["body"])
                else:
                    fields = {"action", "repo", "ticket", "choice"}
                    if payload.get("choice") == "custom" and "body" in payload:
                        fields.add("body")
                    if set(payload) != fields or payload["action"] != "confirm":
                        return self.reply(403, {"error": "Confirmação inválida."})
                    result = gate.confirm(number, payload["ticket"], payload["choice"],
                                          **({"body": payload["body"]} if "body" in payload else {}))
                return self.reply(200, result)
            except DecisionError as exc:
                return self.reply(409, {"error": str(exc)})
            except github.GitHubError as exc:
                return self.reply(502, {"error": str(exc)})
        try:
            self.reply(*self.server.simulation(payload))
        except ValueError as exc:
            self.reply(400, {"error": str(exc)})
