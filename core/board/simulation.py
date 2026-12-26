"""Estado em memória para o experimento do painel Relentless."""

from copy import deepcopy
from datetime import datetime, timedelta, timezone
from unicodedata import category


STATES = ("todo", "in-progress", "review", "blocked", "done")
TYPES = ("enhancement", "bug", "documentation", "investigation", "epic", "issue")
ASSIGNEES = {
    "todo": "", "in-progress": "Implementador", "review": "Revisor",
    "blocked": "Responsável", "done": "",
}
PLAY_STEPS = (
    ("review", "done", "Revisor", "concluiu"),
    ("in-progress", "review", "QA", "enviou"),
    ("todo", "in-progress", "Implementador", "iniciou"),
) * 2
# Sample paths apply only to the initial demo cards. User moves are recorded verbatim.
SAMPLE_PATHS = {
    "todo": ("todo",),
    "in-progress": ("todo", "in-progress"),
    "review": ("todo", "in-progress", "review"),
    "blocked": ("todo", "in-progress", "blocked"),
    "done": ("todo", "in-progress", "review", "done"),
}
SAMPLE_ACTORS = {"todo": "Planejador", "in-progress": "Implementador", "review": "QA",
                 "blocked": "Orquestrador", "done": "Revisor"}
STATE_NAMES = {
    "todo": "A fazer", "in-progress": "Em andamento", "review": "Revisão",
    "blocked": "Bloqueado", "done": "Concluído",
}
SEED = (
    (101, "Filtrar por marco", "Mostrar apenas as issues do marco selecionado e permitir limpar o filtro.", "todo", "enhancement", "Painel local", None),
    (102, "Mostrar issues sem responsável", "Exibir quem ainda precisa receber um responsável no painel.", "todo", "enhancement", "Painel local", None),
    (103, "Mapear falhas de instalação", "Identificar onde a instalação falha em um projeto recém-criado.", "todo", "investigation", "Instalação", None),
    (104, "Atualizar cartões após mover", "Refletir a mudança no cartão sem recarregar a página.", "in-progress", "bug", "Painel local", None),
    (105, "Exibir o link da PR", "Abrir a solicitação de mudança diretamente pelo cartão da issue.", "in-progress", "enhancement", "Painel local", None),
    (106, "Documentar instalação no Codex", "Incluir os comandos de instalação e o passo de confiar no projeto.", "in-progress", "documentation", "Instalação", None),
    (107, "Revalidar a revisão após alteração", "Solicitar nova revisão quando a PR receber um commit depois da aprovação.", "review", "bug", "Fluxo de revisão", 211),
    (108, "Registrar o resultado da QA", "Anexar à PR o resultado das verificações executadas no ambiente local.", "review", "enhancement", "Fluxo de revisão", 212),
    (109, "Definir ordem dos cartões", "Escolher a ordenação padrão de cada coluna do painel.", "blocked", "investigation", "Painel local", None),
    (110, "Escolher merge padrão", "Definir a configuração inicial de merge para novas instalações.", "blocked", "investigation", "Instalação", None),
    (111, "Preservar etiquetas do projeto", "Manter etiquetas existentes ao configurar o plugin em um repositório.", "done", "bug", "Instalação", 207),
    (112, "Listar decisões em aberto", "Exibir as issues que aguardam uma resposta para o trabalho continuar.", "done", "enhancement", "Painel local", 208),
    (113, "Explicar a revisão isolada", "Descrever como a pessoa revisora recebe o diff, os critérios e a evidência de QA.", "done", "documentation", "Fluxo de revisão", 209),
)
DECISIONS = {
    109: ("Como ordenar os cartões por padrão?", ["Mais recentes primeiro", "Mais antigos primeiro"]),
    110: ("Qual deve ser o modo de merge padrão?", ["Aprovação humana", "Merge automático"]),
}
SEED_COMMENTS = {
    101: ("Planejador", "O filtro precisa incluir a opção de mostrar todos os marcos."),
    104: ("Implementador", "Já reproduzi o atraso ao mover dois cartões seguidos."),
    107: ("Revisor", "Vou verificar a aprovação quando a PR recebe um commit novo."),
    108: ("QA", "Validei o resultado com uma checagem que passou e outra que falhou."),
}


def utc_now():
    return datetime.now(timezone.utc)


class Simulation:
    def __init__(self):
        self.version = 0
        self._reset()

    def _reset(self):
        self.running = False
        self.steps = 0
        self.issues = {}
        now = utc_now()
        for index, (number, title, body, state, kind, milestone, pr) in enumerate(SEED):
            at = (now - timedelta(minutes=30 - index)).isoformat()
            question, options = DECISIONS.get(number, ("", []))
            path = SAMPLE_PATHS[state]
            last = datetime.fromisoformat(at)
            times = [(last - timedelta(minutes=12 * n)).isoformat()
                     for n in reversed(range(len(path)))]
            issue = self._issue(number, title, body, milestone, kind, times[0], "Planejador")
            for stage, event_time in zip(path[1:], times[1:]):
                self._move(issue, stage, SAMPLE_ACTORS[stage], event_time)
            issue.update(question=question, options=list(options), pending=bool(question), pr=pr)
            if question:
                issue["labels"].append("human:pending")
            if number in SEED_COMMENTS:
                author, comment = SEED_COMMENTS[number]
                self._comment(issue, author, comment, at)
            self.issues[number] = issue
        self.events = [
            {"number": number, "at": self.issues[number]["updatedAt"], "text": message}
            for number, message in (
                (113, "Revisor concluiu #113"),
                (110, "#110 aguarda uma decisão sobre o merge"),
                (108, "QA enviou #108 para revisão"),
                (104, "Implementador iniciou #104"),
            )
        ]

    @staticmethod
    def _issue(number, title, body, milestone, kind, at, author):
        return {
            "number": number, "title": title, "body": body, "state": "todo",
            "labels": ["state:todo", kind], "type": kind, "milestone": milestone,
            "assignee": ASSIGNEES["todo"], "author": author, "updatedAt": at,
            "history": [{"from": None, "to": "todo", "actor": author, "at": at}],
            "commentCount": 0, "pending": False, "url": "", "pr": None,
            "comments": [], "question": "", "options": [],
        }

    def snapshot(self):
        return deepcopy({
            "issues": list(self.issues.values()), "events": self.events,
            "running": self.running, "version": self.version,
        })

    def _record(self, message, issue=None, at=None):
        at = at or utc_now().isoformat()
        number = 0
        if issue is not None:
            issue["updatedAt"] = at
            number = issue["number"]
        self.events.insert(0, {"number": number, "at": at, "text": message})
        self.version += 1

    @staticmethod
    def _comment(issue, author, body, at):
        issue["comments"].append({"author": author, "body": body, "at": at})
        issue["commentCount"] = len(issue["comments"])

    @staticmethod
    def _move(issue, state, actor, at):
        issue["history"].append({"from": issue["state"], "to": state, "actor": actor, "at": at})
        issue["labels"].remove(f"state:{issue['state']}")
        issue["labels"].insert(0, f"state:{state}")
        issue.update(state=state, assignee=ASSIGNEES[state], updatedAt=at)

    @staticmethod
    def _read_text(payload, field, display, limit, required=False):
        value = payload.get(field, "")
        if not isinstance(value, str):
            raise ValueError(f"{display} deve ser um texto.")
        value = value.strip()
        if required and not value:
            raise ValueError(f"Preencha o campo {display.lower()}.")
        if len(value) > limit:
            raise ValueError(f"{display} deve ter até {limit} caracteres.")
        return value

    @staticmethod
    def _read_decision(payload):
        body = payload.get("body", "")
        if not isinstance(body, str):
            raise ValueError("Decisão deve ser um texto.")
        if len(body) > 4000:
            raise ValueError("Decisão deve ter até 4000 caracteres.")
        if any(category(c) in ("Cc", "Cs") and c not in "\n\t" for c in body):
            raise ValueError("Decisão não pode conter caracteres de controle.")
        body = body.strip()
        if not body:
            raise ValueError("Preencha o campo decisão.")
        return body

    def apply(self, payload):
        if not isinstance(payload, dict):
            raise ValueError("Envie um objeto com a ação.")
        action = payload.get("action")
        if action == "play":
            if not self.running:
                self.running = True
                self.steps = 0
                self._record("Simulação iniciada")
            return
        if action == "pause":
            if self.running:
                self.running = False
                self._record("Simulação pausada")
            return
        if action == "reset":
            self._reset()
            self._record("Simulação reiniciada")
            return
        if action == "create":
            title = self._read_text(payload, "title", "Título", 120, required=True)
            body = self._read_text(payload, "body", "Descrição", 4000)
            milestone = self._read_text(payload, "milestone", "Marco", 100)
            kind = payload.get("type", "issue")
            if kind not in TYPES:
                raise ValueError("Tipo de issue inválido.")
            number = max(self.issues) + 1
            at = utc_now().isoformat()
            issue = self._issue(number, title, body, milestone, kind, at, "Você")
            self.issues[number] = issue
            self._record(f"Você criou #{number}", issue, at)
            return
        if action not in ("move", "decide", "comment"):
            raise ValueError("Ação inválida.")

        number = payload.get("number")
        if type(number) is not int or number not in self.issues:
            raise ValueError("Issue não encontrada.")
        issue = self.issues[number]
        at = utc_now().isoformat()
        if action == "move":
            state = payload.get("state")
            if state not in STATES:
                raise ValueError("Coluna inválida.")
            if issue["pending"]:
                raise ValueError("Registre a decisão antes de mover esta issue.")
            if state != issue["state"]:
                self._move(issue, state, "Você", at)
                self._record(f"Você moveu #{number} para {STATE_NAMES[state]}", issue, at)
        elif action == "decide":
            choice = payload.get("choice")
            if not issue["pending"]:
                raise ValueError("Esta issue não aguarda uma decisão.")
            if choice == "custom":
                decision = self._read_decision(payload)
            elif type(choice) is int and 0 <= choice < len(issue["options"]):
                decision = issue["options"][choice]
            else:
                raise ValueError("Opção inválida.")
            issue["labels"].remove("human:pending")
            issue["labels"].append("human:decided")
            issue["pending"] = False
            self._move(issue, "in-progress", "Você", at)
            self._comment(issue, "Você", f"Decisão: {decision}", at)
            self._record(f"Você decidiu em #{number}: {decision}", issue, at)
        else:
            body = self._read_text(payload, "body", "Comentário", 4000, required=True)
            self._comment(issue, "Você", body, at)
            self._record(f"Você comentou em #{number}", issue, at)

    def tick(self):
        if not self.running:
            return
        for source, target, actor, verb in PLAY_STEPS[self.steps:] + PLAY_STEPS[:self.steps]:
            issue = next(
                (item for item in self.issues.values() if item["state"] == source and not item["pending"]),
                None,
            )
            if issue is not None:
                at = utc_now().isoformat()
                self._move(issue, target, actor, at)
                self.steps += 1
                self.running = self.steps < len(PLAY_STEPS)
                self._record(f"{actor} {verb} #{issue['number']} → {STATE_NAMES[target]}", issue, at)
                return
        self.running = False
        self._record("Simulação concluída")
