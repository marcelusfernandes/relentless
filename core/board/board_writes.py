"""Shared GitHub reads, human previews and single-use confirmations for the board."""
import re
import secrets
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from decision_github import Client
from github_source import GitHubError


class DecisionError(RuntimeError):
    """No automatic retry. The user must inspect the current request again."""


STALE = "A solicitação mudou ou expirou. Confira as opções atualizadas."
MARKERS = ("<!-- relentless:author=agent -->", "<!-- relentless:decision-request -->",
           "<!-- relentless-cloud:agent -->")
CUSTOM_PREFIX = "☺️ **Decisão**\n\n"


def _text(value, limit):
    if (not isinstance(value, str) or not value.strip() or len(value) > limit or
            re.search(r"[\x00-\x08\x0b-\x1f\x7f-\x9f\ud800-\udfff]|<!--", value)):
        raise DecisionError(f"Use de 1 a {limit} caracteres, sem controles ou comentários HTML.")
    return value.strip()


def _author(login):
    return f'<!-- relentless:author=human decider="{login}" -->'


def _answer(login, request, option):
    key = option["key"]
    if key == "custom":
        text = CUSTOM_PREFIX + option["body"]
    elif key == "continue":
        text = "☺️ continue"
    else:
        # Never forward a whole Markdown block, mention or agent marker as human input.
        title = option["title"].replace("`", "")
        if (not re.fullmatch(r"[1-9][0-9]?", key) or not title.strip() or
                re.search(r"[@<>\x00-\x1f\x7f-\x9f\ud800-\udfff]", title)):
            return None
        text = f"☺️ Chose **option {key}** — {title}"
    return (f"{text}\n\n{_author(login)}\n"
            f'<!-- relentless:decision option="{key}" -->\n'
            f'<!-- board:request={request["id"]} version={request["updated_at"]} -->')


def _custom(login, request, body):
    # The runtime reads at most 4,000 characters, including the authorship markers.
    choice = dict(key="custom", title="Decisão escrita", detail="", recommended=False,
                  body=_text(body, 3700))
    choice["preview"] = _answer(login, request, choice)
    return choice


class BoardWrites:
    discussion_marker = ""

    def __init__(self, repo, decider_id):
        self.repo = repo
        self.client = Client(repo)
        self.decider_id = decider_id
        self.tickets = {}
        self.lock = threading.Lock()

    def _notify(self, number, kind, comment_id):
        """Only the local board has a corresponding checkout to notify."""

    def _read(self, number, *, decision):
        # The mirror is for display only. Check authoritative data before any write.
        gh = self.client
        try:
            with ThreadPoolExecutor(max_workers=5) as pool:
                reads = [pool.submit(gh.user), pool.submit(gh.repository),
                         pool.submit(gh.issue, number), pool.submit(gh.comments, number)]
                event_read = pool.submit(gh.events, number) if decision else None
                user, repo, issue, comments = [r.result() for r in reads]
                events = event_read.result() if event_read else []
            login = user["login"]
            self._authorize(user, repo)
            labels = {label["name"] for label in issue["labels"]}
            if ("pull_request" in issue or issue["number"] != number or issue.get("locked") or
                    issue["repository_url"] != f"https://api.github.com/repos/{self.repo}"):
                raise DecisionError("Esta issue não aceita publicações pelo painel.")
            return login, repo, issue, labels, comments, events
        except (KeyError, TypeError, AttributeError):
            raise DecisionError("O GitHub não confirmou a conta e a issue.") from None

    def comment(self, number, updated_at, body):
        """Publish discussion only. Never set a label or consume a decision."""
        body = _text(body, 4000)
        with self.lock:
            login, _, issue, labels, comments, _ = self._read(number, decision=False)
            self._check_comment(issue, labels, comments)
            if not updated_at or issue.get("updated_at") != updated_at:
                raise DecisionError("A issue mudou. Atualize os comentários antes de publicar.")
            text = f"☺️ **Comentário**\n\n{body}\n\n{_author(login)}" + self.discussion_marker
            try:
                posted = self.client.post_comment(number, text)
                if (not posted.get("id") or posted.get("body") != text or
                        (posted.get("user") or {}).get("id") != self.decider_id):
                    raise GitHubError("Resposta inesperada.")
            except GitHubError:
                raise DecisionError("Publicação não confirmada. Confira os comentários antes de repetir.") from None
            self.tickets = {k: v for k, v in self.tickets.items() if v[1] != number}
            self._notify(number, "comment", posted["id"])
            return {"commented": True}

    def prepare(self, number):
        identity, version, data = self._snapshot(number)
        with self.lock:
            now = time.monotonic()
            self.tickets = {k: v for k, v in self.tickets.items() if v[0] > now}
            if len(self.tickets) >= 64:
                self.tickets.pop(next(iter(self.tickets)))
            ticket = secrets.token_urlsafe(32)
            self.tickets[ticket] = (now + 300, number, identity, version)
        return dict(data, ticket=ticket)

    def confirm(self, number, ticket, choice, body=None):
        # Serialize submissions across tabs and consume the ticket even on failure.
        with self.lock:
            saved = self.tickets.pop(ticket, None)
            if not saved or saved[0] <= time.monotonic() or saved[1] != number:
                raise DecisionError(STALE)
            if body is not None and choice != "custom":
                raise DecisionError(STALE)
            identity, version, data = self._snapshot(number, body)
            selected = next((o for o in data["options"] if o["key"] == choice), None)
            if saved[2:] != (identity, version) or not selected:
                raise DecisionError(STALE)
            self.tickets = {k: v for k, v in self.tickets.items() if v[1] != number}
            if not data["partial"]:
                try:
                    posted = self.client.post_comment(number, selected["preview"])
                except GitHubError:
                    raise DecisionError("O GitHub não confirmou o comentário. Confira a issue antes de repetir.") from None
                try:
                    after, current, fresh = self._snapshot(number)
                    if (after != identity or not fresh["partial"] or not posted.get("id") or
                            current[1] != posted["id"] or
                            fresh["options"] != [selected] or posted.get("body") != selected["preview"] or
                            (posted.get("user") or {}).get("id") != self.decider_id):
                        raise DecisionError(STALE)
                except (GitHubError, DecisionError):
                    raise DecisionError("Comentário enviado. Não foi possível revalidar a issue para retomar.") from None
            self._finish(number, identity)
            self._notify(number, "decision", version[1] if data["partial"] else posted["id"])
            return {"registered": True}
