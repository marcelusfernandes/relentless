"""Human-confirmed decisions for one explicitly enabled, owner-operated Cloud repo."""
from datetime import datetime

from board_writes import (BoardWrites, CUSTOM_PREFIX, DecisionError, MARKERS, STALE,
                          _answer, _author, _custom)
from decision_options import parse_options
from github_source import GitHubError


UNAVAILABLE = "Não encontrei um pedido ativo e verificável do Cloud. Confira os comentários."
COMMENT_PAUSED = "Aguarde a retomada da decisão antes de publicar outro comentário."


class CloudDecisions(BoardWrites):
    def __init__(self, repo, decider_id, bot_id):
        if any(type(i) is not int or i <= 0 for i in (decider_id, bot_id)):
            raise ValueError("Informe os IDs numéricos do proprietário e do bot do Cloud.")
        super().__init__(repo, decider_id)
        self.bot_id = bot_id

    def _authorize(self, user, repo):
        login = user["login"]
        if (user["id"] != self.decider_id or user["type"] != "User" or
                repo["owner"]["id"] != self.decider_id or not repo["permissions"]["push"] or
                repo["full_name"] != self.repo or login.lower() != self.repo.split("/")[0].lower()):
            raise DecisionError("A conta ativa do gh precisa ser o proprietário configurado.")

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

    def _check_comment(self, issue, labels, comments):
        if "human:pending" in labels:
            _, discussion = self._discussion(comments)
            if issue.get("state") != "open" or "human:decided" in labels or self._has_answer(discussion):
                raise DecisionError(COMMENT_PAUSED)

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

    def _finish(self, number, identity):
        try:
            labels = self.client.mark_decided(number)
            if not any(label.get("name") == "human:decided" for label in labels):
                raise GitHubError("Label ausente.")
        except GitHubError:
            raise DecisionError("Comentário registrado. O GitHub não confirmou a retomada. Confira a issue.") from None
