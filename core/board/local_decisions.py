"""Human actions in the current GitHub checkout, independent of a Cloud worker."""
import hashlib
import json
import re
from dataclasses import dataclass
from datetime import datetime

import board_events
from board_writes import (BoardWrites, CUSTOM_PREFIX, DecisionError, MARKERS, STALE,
                          _answer, _author, _custom)
from decision_options import parse_options
from github_source import GitHubError, _utc_timestamp


CLOUD_ONLY = "Este pedido requer a configuração do Cloud. Confira a origem da pendência."
BAD_CONFIG = "Confira decider.github e decider.name em .relentless/config.json."
LOGIN = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}")


def decider(config):
    """An unreadable or malformed configuration must not grant fallback authority."""
    try:
        if config.is_symlink() or config.parent.is_symlink():
            raise DecisionError(BAD_CONFIG)
        data = json.loads(config.read_text(encoding="utf-8"))["decider"]
        login = data["github"]
        name = data.get("name", login)
        if (not LOGIN.fullmatch(login) or not name.strip() or len(name) > 150 or
                re.search(r'["<>\x00-\x1f\x7f]|--', name)):
            raise DecisionError(BAD_CONFIG)
        return login.lower(), name
    except FileNotFoundError:
        return None
    except (ValueError, OSError, KeyError, AttributeError, TypeError):
        raise DecisionError(BAD_CONFIG) from None


@dataclass(frozen=True)
class Pending:
    issue_id: int
    event_id: int
    labels: frozenset
    author: str
    source: str


def _active_request(events, comments):
    """Bind options to the account that actually raised this pending label."""
    changes = [e for e in events if e.get("event") in ("labeled", "unlabeled") and
               (e.get("label") or {}).get("name") in ("human:pending", "human:decided")]
    pending = next(e for e in reversed(changes) if e["label"]["name"] == "human:pending")
    if (pending["event"] != "labeled" or type(pending["id"]) is not int or
            any(e["event"] == "labeled" for e in changes[changes.index(pending)+1:])):
        raise DecisionError(STALE)
    actor = pending["actor"]
    if actor["type"] == "Bot":
        raise DecisionError(CLOUD_ONLY)
    if actor["type"] != "User" or not actor["id"]:
        raise DecisionError(STALE)
    previous = max((e["created_at"] for e in changes[:changes.index(pending)]), default="")
    start = datetime.fromisoformat(pending["created_at"].replace("Z", "+00:00"))
    for row in reversed(comments):
        body = row.get("body") or ""
        if MARKERS[1] not in body:
            continue
        created = datetime.fromisoformat(row["created_at"].replace("Z", "+00:00"))
        # request-decision.sh posts the question just before applying the label.
        if row["created_at"] <= previous or (start - created).total_seconds() > 300:
            continue
        if MARKERS[2] in body and row["user"]["type"] == "Bot":
            raise DecisionError(CLOUD_ONLY)
        if (row["user"]["id"] == actor["id"] and row["user"]["type"] == "User"
                and MARKERS[0] in body):
            return pending, row
    return pending, None


class LocalDecisions(BoardWrites):
    discussion_marker = "\n<!-- relentless:discussion -->"

    def __init__(self, repo, repo_id, user, root, current_repo):
        if (type(repo_id) is not int or repo_id <= 0 or type(user.get("id")) is not int
                or user["id"] <= 0 or user.get("type") != "User"
                or not isinstance(user.get("login"), str) or not LOGIN.fullmatch(user["login"])):
            raise ValueError("Não foi possível verificar o projeto e a conta do gh.")
        super().__init__(repo, user["id"])
        self.repo_id = repo_id
        self.login = user["login"]
        self.config = root / ".relentless" / "config.json"
        self.current_repo = current_repo

    def _notify(self, number, kind, comment_id):
        board_events.record(self.repo, number, kind, comment_id)

    def _authorize(self, user, repo):
        try:
            origin = self.current_repo()
        except ValueError:
            raise DecisionError("Não foi possível verificar o origin deste projeto.") from None
        if (origin.lower() != self.repo.lower() or user["type"] != "User" or
                (user["id"], user["login"]) != (self.decider_id, self.login) or
                (repo["id"], repo["full_name"]) != (self.repo_id, self.repo) or
                repo.get("archived") or repo.get("disabled") or repo.get("has_issues") is False):
            raise DecisionError("Confira o projeto e a conta ativa do gh. Reabra o painel.")

    def _decider(self, repo):
        configured = decider(self.config)
        permissions = repo.get("permissions") or {}
        admin = permissions.get("admin") is True or repo["owner"]["id"] == self.decider_id
        if configured:
            login, name = configured
            if login != self.login.lower():
                raise DecisionError(f"Neste projeto, só @{login} pode confirmar decisões.")
            if not (admin or permissions.get("push") or permissions.get("triage")):
                raise DecisionError("A conta do gh precisa de permissão para editar etiquetas.")
            return name
        if not admin:
            raise DecisionError("Sem decisor configurado, só o titular ou administrador pode decidir.")
        return self.login

    def _check_comment(self, issue, labels, comments):
        if "human:pending" in labels:
            if issue.get("state") != "open" or "human:decided" in labels:
                raise DecisionError("Confira a situação da pendência antes de comentar.")
            if any(MARKERS[2] in (row.get("body") or "") and
                   (row.get("user") or {}).get("type") == "Bot" for row in comments):
                raise DecisionError(CLOUD_ONLY)

    def _snapshot(self, number, custom_body=None):
        login, repo, issue, labels, comments, events = self._read(number, decision=True)
        try:
            name = self._decider(repo)
            if (issue["state"] != "open" or "human:pending" not in labels or
                    "human:decided" in labels or {s for s in labels if s.startswith("state:")}
                    not in ({"state:blocked"}, {"state:review"})):
                raise DecisionError(STALE)
            pending, request = _active_request(events, comments)
            # The description is the question when no agent has posted options. Its
            # updated_at changes on our own comment, so bind the actual content instead.
            question = request["body"] if request else ""
            source = json.dumps([issue.get("title"), issue.get("body"), request and request["id"],
                                 request and request["updated_at"], question], ensure_ascii=False)
            revision = hashlib.sha256(source.encode()).hexdigest()[:24]
            context = Pending(issue["id"], pending["id"], frozenset(labels), name, revision)
            ref = dict(id=request["id"] if request else issue["id"], updated_at=revision)
            tag = f'<!-- board:pending={pending["id"]} -->'
            answers = [r for r in comments if tag in (r.get("body") or "") and
                       r["user"]["id"] == self.decider_id and r["user"]["type"] == "User"]
            options = []
            for choice in parse_options(question):
                preview = _answer(name, ref, choice)
                if preview and choice["key"] != "continue":
                    options.append(dict(choice, preview=preview))
            answer = answers[-1] if answers else None
            if answer:
                body = answer["body"]
                if len(answers) != 1 or custom_body is not None or answer["user"]["login"] != login:
                    raise DecisionError(STALE)
                if body.startswith(CUSTOM_PREFIX):
                    custom_body = body[len(CUSTOM_PREFIX):].partition("\n\n" + _author(name))[0]
            if custom_body is not None:
                options.append(_custom(name, ref, custom_body))
            for choice in options:
                choice["preview"] += "\n" + tag
            if answer:
                options = [o for o in options if o["preview"] == answer["body"]]
                if not options:
                    raise DecisionError("A resposta ou o pedido mudou. Confira a decisão no GitHub.")
            latest = comments[-1] if comments else {}
            version = (issue["updated_at"], answer["id"] if answer else None,
                       latest.get("id"), latest.get("updated_at"), answer and answer["updated_at"])
            return context, version, dict(login=login, options=options, partial=bool(answer),
                                          requestBody=question, unstructured=not request,
                                          updatedAt=_utc_timestamp(issue["updated_at"]))
        except (ValueError, KeyError, TypeError, AttributeError, StopIteration):
            raise DecisionError("Não foi possível verificar a pendência desta issue no GitHub.") from None

    def _finish(self, number, identity):
        try:
            self.client.finish_local_decision(number, identity.labels)
        except GitHubError:
            raise DecisionError("Resposta salva. Confira as etiquetas e reabra a issue para concluir "
                                "a decisão sem publicar outra resposta.") from None
