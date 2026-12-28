"""Limited GitHub transport for decisions submitted through the board."""

import json
import os
import subprocess
from typing import Optional

from github_source import GitHubError, validate_repo


def _request(endpoint: str, *, payload: Optional[dict] = None, paginate: bool = False,
             method: Optional[str] = None):
    method = method or ("GET" if payload is None else "POST")
    command = ["gh", "api", "--hostname", "github.com", "--method", method]
    if paginate:
        command.extend(["--paginate", "--slurp"])

    stdin_args = {"stdin": subprocess.DEVNULL}
    if payload is not None:
        command.extend(["--input", "-"])
        stdin_args = {"input": json.dumps(payload)}
    command.append(endpoint)

    env = {
        **os.environ,
        "GH_PROMPT_DISABLED": "1",
        "GH_PAGER": "cat",
        "GH_NO_UPDATE_NOTIFIER": "1",
    }
    env.pop("GH_FORCE_TTY", None)
    try:
        result = subprocess.run(
            command,
            **stdin_args,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
            timeout=20,
            shell=False,
            check=True,
            env=env,
        )
        return json.loads(result.stdout)
    except FileNotFoundError:
        raise GitHubError("CLI do GitHub (gh) não encontrada.") from None
    except subprocess.TimeoutExpired:
        raise GitHubError("Tempo limite na comunicação com o GitHub.") from None
    except subprocess.CalledProcessError as exc:
        # gh emits the API error object on stdout. Do not expose its raw contents.
        if "rate limit" in str(exc.stdout or "").lower():
            raise GitHubError("Limite de consultas do GitHub atingido. Tente novamente mais tarde.") from None
        raise GitHubError("Falha na comunicação com o GitHub pelo gh.") from None
    except OSError:
        raise GitHubError("Falha na comunicação com o GitHub pelo gh.") from None
    except ValueError:
        raise GitHubError("Resposta inválida do GitHub.") from None


def _object(data) -> dict:
    if not isinstance(data, dict):
        raise GitHubError("Resposta inválida do GitHub.")
    return data


def _rows(data) -> list[dict]:
    if not isinstance(data, list):
        raise GitHubError("Resposta inválida do GitHub.")
    return [_object(row) for row in data]


class Client:
    def __init__(self, repo: str):
        self._repo_endpoint = f"repos/{validate_repo(repo)}"

    def _issue_endpoint(self, number: int) -> str:
        if type(number) is not int or number < 1:
            raise ValueError("Número da issue inválido.")
        return f"{self._repo_endpoint}/issues/{number}"

    def _issue_pages(self, number: int, resource: str) -> list[dict]:
        endpoint = f"{self._issue_endpoint(number)}/{resource}?per_page=100"
        pages = _request(endpoint, paginate=True)
        if not isinstance(pages, list):
            raise GitHubError("Resposta inválida do GitHub.")
        return [row for page in pages for row in _rows(page)]

    def user(self) -> dict:
        return _object(_request("user"))

    def repository(self) -> dict:
        return _object(_request(self._repo_endpoint))

    def issue(self, number: int) -> dict:
        return _object(_request(self._issue_endpoint(number)))

    def comments(self, number: int) -> list[dict]:
        return self._issue_pages(number, "comments")

    def events(self, number: int) -> list[dict]:
        return self._issue_pages(number, "events")

    def post_comment(self, number: int, body: str) -> dict:
        endpoint = f"{self._issue_endpoint(number)}/comments"
        return _object(_request(endpoint, payload={"body": body}))

    def mark_decided(self, number: int) -> list[dict]:
        endpoint = f"{self._issue_endpoint(number)}/labels"
        return _rows(_request(endpoint, payload={"labels": ["human:decided"]}))

    def finish_local_decision(self, number: int, labels: set[str]) -> list[dict]:
        """Swap both local gate and workflow state in one GitHub label update."""
        states = {label for label in labels if label.startswith("state:")}
        if ("human:pending" not in labels or "human:decided" in labels or
                states not in ({"state:blocked"}, {"state:review"})):
            raise GitHubError("Pendência inválida.")
        final = (labels - states - {"human:pending"}) | {"human:decided", "state:todo"}
        endpoint = f"{self._issue_endpoint(number)}/labels"
        rows = _rows(_request(endpoint, method="PUT", payload={"labels": sorted(final)}))
        if {row.get("name") for row in rows} != final:
            raise GitHubError("O GitHub não confirmou as etiquetas.")
        return rows
