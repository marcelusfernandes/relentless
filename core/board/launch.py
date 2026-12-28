"""Launch a loopback board from an installed plugin, in the caller's project."""
import argparse
import errno
import os
from pathlib import Path
import subprocess
import sys
import threading
import webbrowser

if sys.version_info < (3, 9):
    sys.exit("Relentless board requires Python 3.9+.")

from cloud_decisions import CloudDecisions
from decision_github import Client
from github_source import GitHubError, from_remote, validate_repo
from local_decisions import LocalDecisions
from server import BoardServer

DEFAULT_PORT = 4782
PROJECT_HINT = "Use --repo OWNER/REPO ou --demo para simular sem GitHub."


def capture(command, message):
    try:
        return subprocess.run(
            command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, encoding="utf-8", timeout=10, check=True,
            env={**os.environ, "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_PAGER": "cat"},
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError, UnicodeError):
        raise ValueError(message) from None


def current_repo():
    try:
        return from_remote(capture(["git", "remote", "get-url", "origin"],
                                   "Não foi possível detectar o projeto Git pelo remote origin."))
    except ValueError as exc:
        raise ValueError(f"{exc} {PROJECT_HINT}") from None


def check_github(repos, metadata=None):
    help_text = capture(["gh", "api", "--help"], "Instale o GitHub CLI (gh) ou use --demo.")
    if "--slurp" not in help_text or "--paginate" not in help_text:
        raise ValueError("Atualize o gh para uma versão com gh api --paginate --slurp.")
    canonical = {}
    for name in repos:
        key = name.lower()
        if key in canonical:
            continue
        try:
            details = Client(name).repository()
            full_name = validate_repo(details.get("full_name"))
        except (ValueError, GitHubError) as exc:
            raise ValueError(
                f"{name}: {exc} Verifique gh auth status e o acesso ao repositório, ou use --demo."
            ) from None
        if full_name.lower() != key:
            raise ValueError(f"{name} mudou de endereço. Confira o projeto e use --repo {full_name}.")
        canonical[key] = full_name
        if metadata is not None:
            metadata[key] = details
    return canonical


def targets(args):
    if args.demo:
        return [], None
    metadata = {}
    origin = None if args.repo else current_repo()
    repos = check_github(args.repo or [origin], metadata)
    gate = None
    if args.cloud_decisions:
        gate = CloudDecisions(repos[args.cloud_decisions.lower()], args.decider_id, args.request_bot_id)
    elif not args.read_only:
        # Explicit entries in the picker never borrow another checkout's decider settings.
        try:
            key = (origin or current_repo()).lower()
            if key in repos:
                root = Path(capture(["git", "rev-parse", "--show-toplevel"],
                                    "Não foi possível verificar a pasta do projeto."))
                details = metadata[key]
                if (root.is_absolute() and not details.get("archived") and
                        not details.get("disabled") and details.get("has_issues", True)):
                    gate = LocalDecisions(repos[key], details.get("id"), Client(repos[key]).user(),
                                          root, current_repo)
        except (GitHubError, ValueError) as exc:
            print(f"Escrita local indisponível. {exc}", file=sys.stderr)
    return list(repos.values()), gate


def bind(port, repos, gate):
    try:
        return BoardServer(DEFAULT_PORT if port is None else port, repos, gate)
    except OSError as exc:
        if exc.errno != errno.EADDRINUSE:
            raise
        if port is not None:
            raise ValueError(f"Porta {port} ocupada. Escolha outra com --port ou use --port 0.") from None
        # Never open an unrelated service or stop a process already on the default port.
        return BoardServer(0, repos, gate)


def open_browser(url):
    try:
        if webbrowser.open_new_tab(url):
            return
    except (webbrowser.Error, OSError):
        pass  # The printed URL also works on a computer without a browser handler.
    print(f"Abra o painel no navegador: {url}", file=sys.stderr, flush=True)


def main(argv=None):
    parser = argparse.ArgumentParser(prog="board.sh", allow_abbrev=False, description="Relentless · painel local do projeto GitHub")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--demo", action="store_true", help="Somente simulação, sem GitHub")
    source.add_argument("--repo", action="append", type=validate_repo, metavar="OWNER/REPO",
                        help="Projeto no GitHub (repetível). Por padrão, usa o remote origin")
    parser.add_argument("--read-only", action="store_true", help="Desativar publicações no GitHub")
    parser.add_argument("--no-browser", action="store_true", help="Imprimir URL sem abrir o navegador")
    parser.add_argument("--port", type=int, help="Porta local (padrão 4782, 0 para uma porta livre)")
    parser.add_argument("--cloud-decisions", type=validate_repo, metavar="OWNER/REPO",
                        help="Habilitar comentários e decisões em um único --repo do Cloud")
    parser.add_argument("--decider-id", type=int, help="ID GitHub do proprietário que decide")
    parser.add_argument("--request-bot-id", type=int, help="ID GitHub do bot que solicita decisões")
    args = parser.parse_args(argv)
    if args.port is not None and not 0 <= args.port <= 65535:
        parser.error("--port precisa estar entre 0 e 65535.")
    if any(v is not None for v in (args.cloud_decisions, args.decider_id, args.request_bot_id)):
        if (args.read_only or not args.cloud_decisions or
                args.cloud_decisions.lower() not in {name.lower() for name in args.repo or []} or
                (args.decider_id or 0) <= 0 or (args.request_bot_id or 0) <= 0 or
                args.decider_id == args.request_bot_id):
            parser.error("Use --cloud-decisions com um --repo listado, --decider-id e --request-bot-id distintos e positivos.")
    try:
        repos, gate = targets(args)
        app = bind(args.port, repos, gate)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    with app:
        url = app.origin + "/"
        print("GitHub · " + ", ".join(repos) if repos else "Simulação local")
        if isinstance(gate, LocalDecisions):
            print(f"GitHub local · @{gate.login} em {gate.repo}. Decisões exigem confirmação humana.")
        elif gate:
            print(f"Comentários e decisões habilitados somente em {gate.repo}.")
        elif repos:
            print("Somente leitura.")
        print(f"Relentless · {url}  (Ctrl+C para encerrar)", flush=True)
        if not args.no_browser:
            threading.Thread(target=open_browser, args=(url,), daemon=True).start()
        try:
            app.serve_forever()
        except KeyboardInterrupt:
            print("Quadro encerrado.")


if __name__ == "__main__":
    main()
