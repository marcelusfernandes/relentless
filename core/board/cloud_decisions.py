"""Human-confirmed decisions for one explicitly enabled, owner-operated Cloud repo."""
import re
import secrets
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime

from decision_github import Client
from decision_options import parse_options
from github_source import GitHubError


class DecisionError(RuntimeError):
    """No automatic retry. The user must inspect the current request again."""


STALE = "A solicitação mudou ou expirou. Confira as opções atualizadas."
UNAVAILABLE = "Não encontrei um pedido ativo e verificável do Cloud. Confira os comentários."
MARKERS = ("<!-- relentless:author=agent -->", "<!-- relentless:decision-request -->",
           "<!-- relentless-cloud:agent -->")
CUSTOM_PREFIX = "☺️ **Decisão**\n\n"
COMMENT_PAUSED = "Aguarde a retomada da decisão antes de publicar outro comentário."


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


class CloudDecisions:
    def __init__(self, repo, decider_id, bot_id):
        if any(type(i) is not int or i <= 0 for i in (decider_id, bot_id)):
            raise ValueError("Informe os IDs numéricos do proprietário e do bot do Cloud.")
        self.repo = repo
        self.client = Client(repo)
        self.decider_id = decider_id
        self.bot_id = bot_id
        self.tickets = {}
        self.lock = threading.Lock()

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
            if (user["id"] != self.decider_id or user["type"] != "User" or
                    repo["owner"]["id"] != self.decider_id or not repo["permissions"]["push"] or
                    repo["full_name"] != self.repo or login.lower() != self.repo.split("/")[0].lower()):
                raise DecisionError("A conta ativa do gh precisa ser o proprietário configurado.")
            labels = {label["name"] for label in issue["labels"]}
            if ("pull_request" in issue or issue["number"] != number or issue.get("locked") or
                    issue["repository_url"] != f"https://api.github.com/repos/{self.repo}"):
                raise DecisionError("Esta issue não aceita publicações pelo painel.")
            return login, repo, issue, labels, comments, events
        except (KeyError, TypeError, AttributeError):
            raise DecisionError("O GitHub não confirmou a conta e a issue.") from None

    def _from_request_bot(self, row):
        actor = row.get("user") or {}
        return actor.get("id") == self.bot_id and actor.get("type") == "Bot"

    def _discussion(self, comments):
        """Keep discussion separate from the latest bot request and any posted decision."""
        for index in range(len(comments) - 1, -1, -1):
            row = comments[index]
            if self._from_request_bot(row) and MARKERS[1] in (row.get("body") or ""):
                return row, comments[index + 1:]
        return None, comments

    def _has_answer(self, discussion):
        return any((row.get("user") or {}).get("id") == self.decider_id and
                   "<!-- relentless:decision " in (row.get("body") or "") for row in discussion)

    def comment(self, number, updated_at, body):
        """Publish discussion only. Never set a label or consume a decision."""
        body = _text(body, 4000)
        with self.lock:
            login, _, issue, labels, comments, _ = self._read(number, decision=False)
            if "human:pending" in labels:
                _, discussion = self._discussion(comments)
                if issue.get("state") != "open" or "human:decided" in labels or self._has_answer(discussion):
                    raise DecisionError(COMMENT_PAUSED)
            if not updated_at or issue.get("updated_at") != updated_at:
                raise DecisionError("A issue mudou. Atualize os comentários antes de publicar.")
            text = f"☺️ **Comentário**\n\n{body}\n\n{_author(login)}"
            try:
                posted = self.client.post_comment(number, text)
                if (posted.get("body") != text or
                        (posted.get("user") or {}).get("id") != self.decider_id):
                    raise GitHubError("Resposta inesperada.")
            except GitHubError:
                raise DecisionError("Publicação não confirmada. Confira os comentários antes de repetir.") from None
            self.tickets = {k: v for k, v in self.tickets.items() if v[1] != number}
            return {"commented": True}

    def _snapshot(self, number, custom_body=None):
        login, repo, issue, labels, comments, events = self._read(number, decision=True)
        try:
            if (issue["state"] != "open" or "human:pending" not in labels or
                    {s for s in labels if s.startswith("state:")} not in
                    ({"state:blocked"}, {"state:review"})):
                raise DecisionError(STALE)
            if "human:decided" in labels:
                raise DecisionError("A issue já tem human:decided. Confira a retomada no Cloud.")

            request, discussion = self._discussion(comments)
            if not request:
                raise DecisionError(UNAVAILABLE)
            last = comments[-1]
            partial = self._has_answer(discussion)
            if not all(m in request["body"] for m in MARKERS):
                raise DecisionError(UNAVAILABLE)
            pending = next(e for e in reversed(events) if e["event"] == "labeled" and
                           e["label"]["name"] == "human:pending")
            # Cloud posts the request just before adding the label. It can also
            # post a newer request while the same pending label remains active.
            stamp = lambda s: datetime.fromisoformat(s.replace("Z", "+00:00"))
            if (pending["actor"]["id"] != self.bot_id or
                    (stamp(pending["created_at"]) - stamp(request["created_at"])).total_seconds() > 60 or
                    any(e["event"] == "labeled" and e["label"]["name"] == "human:decided" and
                        e["created_at"] >= request["created_at"] for e in events)):
                raise DecisionError(UNAVAILABLE)
            options = []
            for option in parse_options(request["body"]):
                preview = _answer(login, request, option)
                if preview is not None:
                    options.append(dict(option, preview=preview))
            answer_version = None
            if partial:
                # A bot follow-up may follow the owner's answer without superseding the request.
                answer = next(row for row in reversed(discussion) if not self._from_request_bot(row))
                if (custom_body is not None or answer["user"]["id"] != self.decider_id or
                        answer["user"]["type"] != "User" or answer["user"]["login"] != login or
                        answer["author_association"] not in ("OWNER", "MEMBER", "COLLABORATOR")):
                    raise DecisionError(UNAVAILABLE)
                if answer["body"].startswith(CUSTOM_PREFIX):
                    raw = answer["body"][len(CUSTOM_PREFIX):].partition("\n\n" + _author(login))[0]
                    options.append(_custom(login, request, raw))
                options = [o for o in options if o["preview"] == answer["body"]]
                if not options:
                    raise DecisionError(UNAVAILABLE)
                answer_version = (answer["id"], answer["updated_at"])
            elif any(self._from_request_bot(row) for row in discussion):
                raise DecisionError(UNAVAILABLE)
            elif custom_body is not None:
                options.append(_custom(login, request, custom_body))
            identity = (repo.get("id"), issue["id"], login, labels, pending.get("id"),
                        request["id"], request["updated_at"], request["body"])
            version = (issue["updated_at"], last["id"], last["updated_at"], answer_version)
            return identity, version, dict(login=login, options=options, partial=partial,
                                           requestBody=request["body"])
        except (KeyError, TypeError, ValueError, IndexError, StopIteration, AttributeError):
            raise DecisionError(UNAVAILABLE) from None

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
                    if (after != identity or not fresh["partial"] or current[1] != posted.get("id") or
                            fresh["options"] != [selected] or posted.get("body") != selected["preview"] or
                            (posted.get("user") or {}).get("id") != self.decider_id):
                        raise DecisionError(STALE)
                except (GitHubError, DecisionError):
                    raise DecisionError("Comentário enviado. Não foi possível revalidar a issue para retomar.") from None
            try:
                labels = self.client.mark_decided(number)
                if not any(label.get("name") == "human:decided" for label in labels):
                    raise GitHubError("Label ausente.")
            except GitHubError:
                raise DecisionError("Comentário registrado. O GitHub não confirmou a retomada. Confira a issue.") from None
            return {"registered": True}
