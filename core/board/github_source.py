"""Read issues, comments, and state history from GitHub through the gh CLI."""

import json
import os
import re
import subprocess
from datetime import datetime, timezone


class GitHubError(RuntimeError):
    """The GitHub CLI could not return usable data."""


_REPO_PATTERN = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?/[A-Za-z0-9_.-]{1,100}")
_STATES = {"todo", "in-progress", "review", "blocked", "done"}
_NON_COMPLETION_REASONS = {"not_planned", "duplicate"}
_TYPES = {"enhancement", "bug", "investigation", "documentation", "epic"}


def validate_repo(repo: str) -> str:
    if (
        not isinstance(repo, str)
        or not _REPO_PATTERN.fullmatch(repo)
        or repo.rsplit("/", 1)[-1] in {".", ".."}
    ):
        raise ValueError("Repositório inválido. Use OWNER/REPO.")
    return repo


def from_remote(remote: str) -> str:
    """Accept only unambiguous github.com remotes. Never echo a credentialed URL."""
    match = re.fullmatch(
        r"(?:https://github\.com(?::443)?/|git@github\.com:|ssh://git@github\.com(?::22)?/)"
        r"([^/]+/[^/]+)/?", remote, flags=re.IGNORECASE | re.ASCII,
    )
    if match:
        return validate_repo(match[1].removesuffix(".git"))
    raise ValueError("O remote origin precisa apontar para github.com.")


def _get_pages(endpoint: str) -> list[dict]:
    try:
        result = subprocess.run(
            [
                "gh", "api", "--hostname", "github.com", "--method", "GET",
                "--paginate", "--slurp", endpoint,
            ],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
            timeout=30,
            check=True,
            env={**os.environ, "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1"},
        )
    except FileNotFoundError:
        raise GitHubError("CLI do GitHub (gh) não encontrada.") from None
    except subprocess.TimeoutExpired:
        raise GitHubError("Tempo limite ao consultar o GitHub.") from None
    except (OSError, subprocess.CalledProcessError):
        raise GitHubError("Falha ao consultar o GitHub pelo gh.") from None
    except UnicodeError:
        raise GitHubError("Resposta inválida do GitHub.") from None

    try:
        pages = json.loads(result.stdout)
        if not isinstance(pages, list):
            raise ValueError
        rows = []
        for page in pages:
            if not isinstance(page, list) or any(not isinstance(row, dict) for row in page):
                raise ValueError
            rows.extend(page)
        return rows
    except ValueError:
        raise GitHubError("Resposta inválida do GitHub.") from None


def _utc_timestamp(value: str) -> str:
    stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if stamp.tzinfo is None:
        raise ValueError
    return stamp.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def _state(labels: set[str], closed: bool) -> str:
    if closed:
        return "done"
    if len(labels) == 1 and labels <= _STATES:
        return next(iter(labels))
    return "none"


def _issue(row: dict) -> dict:
    labels = [label["name"] for label in row["labels"]]
    states = {label[6:] for label in labels if label.startswith("state:")}
    types = _TYPES.intersection(labels)
    github_state = row["state"]
    state_reason = row.get("state_reason")
    closed = github_state == "closed"
    has_pending_decision = "human:pending" in labels
    state = _state(states, closed)
    conflicts = []
    if len(states) > 1:
        conflicts.append("multiple-state-labels")
    if closed and "done" not in states and state_reason not in _NON_COMPLETION_REASONS:
        conflicts.append("closed-without-done")
    elif github_state == "open" and "done" in states:
        conflicts.append("open-with-done")
    if closed and has_pending_decision:
        conflicts.append("closed-with-pending-decision")
    return {
        "number": row["number"],
        "title": row["title"],
        "body": row["body"] or "",
        "state": state,
        "githubState": github_state,
        "githubStateReason": state_reason,
        "stateConflicts": conflicts,
        "labels": labels,
        "type": next(iter(types)) if len(types) == 1 else "issue",
        "milestone": (row["milestone"] or {}).get("title", ""),
        "assignee": (row["assignee"] or {}).get("login", ""),
        "author": (row["user"] or {}).get("login", ""),
        "updatedAt": _utc_timestamp(row["updated_at"]),
        "commentCount": row["comments"],
        "pending": github_state == "open" and has_pending_decision,
        "url": row["html_url"],
    }


def list_issues(repo: str) -> list[dict]:
    repo = validate_repo(repo)
    rows = _get_pages(f"repos/{repo}/issues?state=all&per_page=100")
    try:
        return [_issue(row) for row in rows if "pull_request" not in row]
    except (AttributeError, KeyError, TypeError, ValueError):
        raise GitHubError("Resposta inválida do GitHub.") from None


def _issue_pages(repo: str, number: int, resource: str) -> list[dict]:
    repo = validate_repo(repo)
    if type(number) is not int or number < 1:
        raise ValueError("Número da issue inválido.")
    return _get_pages(f"repos/{repo}/issues/{number}/{resource}?per_page=100")


def comments(repo: str, number: int) -> list[dict]:
    rows = _issue_pages(repo, number, "comments")
    try:
        return [
            {
                "author": (row["user"] or {}).get("login", ""),
                "body": row["body"] or "",
                "at": _utc_timestamp(row["created_at"]),
            }
            for row in rows
        ]
    except (AttributeError, KeyError, TypeError, ValueError):
        raise GitHubError("Resposta inválida do GitHub.") from None


def _state_events(rows: list[dict]) -> list[tuple]:
    events = []
    for row in rows:
        kind = row["event"]
        label = ""
        if kind in {"labeled", "unlabeled"}:
            name = (row.get("label") or {}).get("name", "")
            if not name.startswith("state:"):
                continue
            label = name[6:]
        elif kind not in {"closed", "reopened"}:
            continue
        at = _utc_timestamp(row["created_at"])
        actor = (row.get("actor") or {}).get("login") or ""
        events.append((kind, label, actor, at))
    return sorted(events, key=lambda event: datetime.fromisoformat(event[3][:-1] + "+00:00"))


def history(repo: str, number: int) -> list[dict]:
    rows = _issue_pages(repo, number, "events")
    try:
        events = _state_events(rows)
    except (AttributeError, KeyError, TypeError, ValueError):
        raise GitHubError("Resposta inválida do GitHub.") from None

    result = []
    labels = set()
    closed = False
    previous = None
    index = 0
    while index < len(events):
        kind, label, actor, at = events[index]
        index += 1
        if kind in {"labeled", "unlabeled"}:
            # A single label swap can produce two adjacent events in either order.
            # Shared actor and timestamp are required to treat them as one change.
            if index < len(events):
                next_kind, next_label, next_actor, next_at = events[index]
                if (
                    {kind, next_kind} == {"labeled", "unlabeled"}
                    and label != next_label
                    and (actor, at) == (next_actor, next_at)
                    and labels == {label if kind == "unlabeled" else next_label}
                ):
                    if kind == "unlabeled":
                        label = next_label
                    labels.clear()
                    kind = "labeled"
                    index += 1
            if kind == "labeled":
                labels.add(label)
            else:
                labels.discard(label)
        else:
            closed = kind == "closed"

        state = _state(labels, closed)
        if state != previous:
            result.append({"from": previous, "to": state, "actor": actor, "at": at})
            previous = state
    return result
