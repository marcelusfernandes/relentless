#!/usr/bin/env bash
# request-decision.sh — post decision-request comment; human:pending + state:blocked (swap, never stack).
# Refuses options that hand manual work to the human and reuses an already open unanswered request.
set -euo pipefail

REPO=""
ISSUE=""
BODY_FILE=""
CONFIG=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

usage() {
  cat <<USAGE
Usage: $(basename "$0") --repo OWNER/NAME --issue N --body-file PATH [--config PATH]

Body file must follow core/templates/decision-request.md.
Config defaults to <git-root>/.relentless/config.json when omitted.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --issue) ISSUE="${2:-}"; shift 2 ;;
    --body-file) BODY_FILE="${2:-}"; shift 2 ;;
    --config) CONFIG="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; usage; exit 2 ;;
  esac
done

if [[ -z "$REPO" || -z "$ISSUE" || -z "$BODY_FILE" ]]; then
  usage; exit 2
fi
[[ -f "$BODY_FILE" ]] || { echo "error: body file not found: $BODY_FILE" >&2; exit 1; }

# 1. Refuse options or recommendation lines that delegate manual work to the human.
if ! DECISION_BODY_FILE="$BODY_FILE" python3 <<'PY'; then
import os, re, sys

body = open(os.environ["DECISION_BODY_FILE"], encoding="utf-8").read()

DECISION_MARKER = (
    r"^[ \t]*(?:#{1,6}[ \t]+)?(?:[-*+][ \t]+)?(?:\*\*|__|\*|_)?[ \t]*"
    r"(?:option[ \t]+[a-z0-9]{1,2}\b|[a-z][).:]|\d{1,2}[).]|\([a-z0-9]{1,2}\)|\[[a-z0-9]{1,2}\])"
)
OPTION_LINE_RE = re.compile(DECISION_MARKER, re.IGNORECASE)
BARE_MARKER_RE = re.compile(DECISION_MARKER + r"[ \t]*(?:\*\*|__|\*|_)?[ \t]*:?[ \t]*$", re.IGNORECASE)
RECOMMENDATION_LINE_RE = re.compile(
    r"^[ \t]*(?:#{1,6}[ \t]+)?(?:[-*+][ \t]+)?(?:\*\*|__|\*|_)?[ \t]*recommend(?:ation|ed)?\b",
    re.IGNORECASE,
)
OPTIONS_HEADING_RE = re.compile(
    r"^[ \t]*(?:#{1,6}[ \t]*)?(?:\*\*|__)?[ \t]*options[ \t]*:?[ \t]*(?:\*\*|__)?[ \t]*:?[ \t]*$",
    re.IGNORECASE,
)
RECOMMENDATION_HEADING_RE = re.compile(
    r"^[ \t]*#{1,6}[ \t]+recommend(?:ation|ed)?\b",
    re.IGNORECASE,
)
ANY_H2_RE = re.compile(r"^[ \t]*#{1,2}[ \t]+\S")
BULLET_RE = re.compile(r"^[ \t]*[-*+][ \t]+\S")
FACT_BULLET_RE = re.compile(
    r"^[ \t]*[-*+][ \t]+(?:\*\*|__)?[A-Za-z][A-Za-z0-9 '/()-]{0,40}?(?:\*\*|__)?[ \t]*:(?:\*\*|__)?(?:[ \t]|$)"
)

MANUAL_VERBS = r"(?:merge|resolve|rebase|push|edit|create|write|fix|implement|commit|apply\s+the\s+patch)"
HUMAN_ACTORS = r"(?:human|person|decider|maintainer|owner|reviewer|user|someone|you)"
HUMAN_VERBS = r"(?:merge|resolve|rebase|push|edit|create|write|fix|implement|commit|update)(?:s|es)?"
HUMAN_MODALS = r"(?:should|must|will|can|could|would|may|needs?\s+to|has\s+to|have\s+to)"

MANUAL_ADVERB_RES = tuple(
    re.compile(p, re.IGNORECASE)
    for p in (
        r"\bmerge[sd]?\s+(?:it\s+|the\s+pull\s+request\s+|the\s+pr\s+)?(?:manually|by\s+hand)\b",
        r"\b(?:resolve|fix)\s+the\s+conflicts?\s+(?:locally|yourself|by\s+hand|manually)\b",
        rf"\b{MANUAL_VERBS}\b[^\n]{{0,60}}?\b(?:by\s+hand|manually|yourself)\b",
        r"\bpush\s+the\s+branch\s+yourself\b",
        r"\bedit\s+the\s+(?:pull\s+request|pr)\s+(?:body|description)\s+(?:yourself|manually|by\s+hand)\b",
        r"\bcreate\s+the\s+files?\s+(?:directly|yourself|manually|by\s+hand)\b",
    )
)
HUMAN_ACTOR_RES = tuple(
    re.compile(p, re.IGNORECASE)
    for p in (
        rf"\b(?:a\s+|the\s+)?{HUMAN_ACTORS}s?\s+(?:{HUMAN_MODALS}\s+)?{HUMAN_VERBS}\b",
        rf"\b(?:ask|have|let|request|tell|get)s?\s+(?:a\s+|the\s+)?{HUMAN_ACTORS}s?\s+(?:to\s+)?{HUMAN_VERBS}\b",
    )
)
CLAUSE_BREAK_RE = re.compile(r"[;,.:—]")
AGENT_WORD_RE = re.compile(r"\bagent\b", re.IGNORECASE)
EXTERNAL_PREREQ_RE = re.compile(
    r"\b(?:permissions?|access|tokens?|credentials?|secrets?|quotas?|limits?|settings?|"
    r"config(?:uration)?s?|billing|installations?|scopes?|(?-i:App))\b",
    re.IGNORECASE,
)
AGENT_CONTINUES_RE = re.compile(
    r"\bthen\s+the\s+agent\s+(?:retries|continues|resumes|runs|reruns|re-runs)\b",
    re.IGNORECASE,
)


def choice_lines(text: str):
    in_options = False
    in_rec = False
    lines = text.splitlines()
    idx = 0
    while idx < len(lines):
        line = lines[idx]
        idx += 1
        stripped = line.strip()
        if not stripped:
            continue
        if stripped == "---":
            in_options = False
            in_rec = False
            continue
        if OPTIONS_HEADING_RE.match(line):
            in_options = True
            in_rec = False
            continue
        if RECOMMENDATION_HEADING_RE.match(line):
            in_options = False
            in_rec = True
            continue
        if ANY_H2_RE.match(line):
            in_options = False
            in_rec = False
            continue
        if BARE_MARKER_RE.match(line):
            while idx < len(lines) and not lines[idx].strip():
                idx += 1
            if idx < len(lines):
                line = f"{line.rstrip()} {lines[idx].strip()}"
                idx += 1
            yield line
            continue
        if OPTION_LINE_RE.match(line) or RECOMMENDATION_LINE_RE.match(line):
            yield line
            continue
        if in_rec:
            yield line
            continue
        if BULLET_RE.match(line):
            if in_options or not FACT_BULLET_RE.match(line):
                yield line
            continue
        if not in_options:
            in_options = False


def clause_before(line: str, start: int) -> str:
    breaks = [m.end() for m in CLAUSE_BREAK_RE.finditer(line, 0, start)]
    return line[breaks[-1] if breaks else 0 : start]


def agent_subject(line: str, match) -> bool:
    return AGENT_WORD_RE.search(clause_before(line, match.start())) is not None


def external_prerequisite(line: str, match) -> bool:
    if AGENT_CONTINUES_RE.search(line) is None:
        return False
    after = line[match.end() : match.end() + 60]
    cut = re.search(r"[;,.]|\bthen\b", after)
    obj = after if cut is None else after[: cut.start()]
    return EXTERNAL_PREREQ_RE.search(obj) is not None


def hands_work_to_human(line: str) -> bool:
    for pat in MANUAL_ADVERB_RES:
        if any(not agent_subject(line, m) for m in pat.finditer(line)):
            return True
    for pat in HUMAN_ACTOR_RES:
        if any(not external_prerequisite(line, m) for m in pat.finditer(line)):
            return True
    return False


for line in choice_lines(body):
    if hands_work_to_human(line):
        quoted = line.strip()
        if len(quoted) > 160:
            quoted = quoted[:157] + "..."
        sys.stderr.write(
            "error: option_delegates_manual_work: nothing was written: "
            f"this option hands work to the human: {quoted!r}\n"
            "Rewrite every option (and the recommendation) as an action the agent executes "
            "after the human chooses, then run request-decision.sh again.\n"
        )
        sys.exit(1)
PY
  exit 1
fi

if ! grep -q 'relentless:decision-request' "$BODY_FILE"; then
  echo "warn: body missing <!-- relentless:decision-request --> marker" >&2
fi
if ! grep -qE '^### [0-9]+\.' "$BODY_FILE"; then
  echo "warn: body may be missing numbered options (### N.)" >&2
fi

# 2. Reuse an already open unanswered decision request on this issue.
ISSUE_JSON="$(gh api "repos/${REPO}/issues/${ISSUE}" 2>/dev/null || true)"  # intentional fail-soft
if [[ -n "$ISSUE_JSON" ]] && jq -e '.labels // [] | map(.name) | index("human:pending") != null' <<<"$ISSUE_JSON" >/dev/null 2>&1; then
  # A request and its board response can be on different pages. Keep the
  # history off argv and refuse to post a duplicate if a page cannot be read.
  read_history() {
    gh api --paginate "repos/${REPO}/issues/${ISSUE}/$1?per_page=100" |
      jq -ces 'if length > 0 and all(.[]; type == "array") then add else error("Invalid issue history") end'
  }
  COMMENTS_JSON="$(read_history comments)"
  EVENTS_JSON="$(read_history events)"
  REUSED_ID="$(python3 3<<<"$COMMENTS_JSON" 4<<<"$EVENTS_JSON" <<'PY'
import json

comments = [c for c in json.load(open(3)) if isinstance(c, dict)
            and not (c.get("body") or "").rstrip().endswith("<!-- relentless:discussion -->")]
events = json.load(open(4))

# A local answer can be saved before the label update succeeds, even when
# the issue itself was the request. Preserve that pending event for recovery.
gate = next((e for e in reversed(events) if e.get("event") == "labeled"
             and (e.get("label") or {}).get("name") in ("human:pending", "human:decided")), None)
if gate and gate["label"]["name"] == "human:pending" and gate.get("id"):
    marker = f'<!-- board:pending={gate["id"]} -->'
    for c in comments:
        body = c.get("body") or ""
        if (marker in body.splitlines() and "<!-- relentless:author=human " in body
                and c.get("author_association") in {"OWNER", "MEMBER", "COLLABORATOR"}
                and "<!-- relentless:decision option=" in body and c.get("id")):
            print(c["id"])
            raise SystemExit(0)

MARKER = "relentless:decision-request"
newest = None
for c in comments:
    body = c.get("body") or ""
    created = c.get("created_at") or ""
    if MARKER in body and created:
        if newest is None or created >= (newest.get("created_at") or ""):
            newest = c

if newest is None:
    raise SystemExit(0)

req_at = newest.get("created_at") or ""
req_id = newest.get("id")

# Keep the legacy reply rule for the remaining comments.
for c in comments:
    created = c.get("created_at") or ""
    body = c.get("body") or ""
    if created > req_at and MARKER not in body:
        raise SystemExit(0)

# Any human:decided label event at or after the request counts as an answer.
for ev in events:
    if not isinstance(ev, dict):
        continue
    if ev.get("event") != "labeled":
        continue
    label = (ev.get("label") or {}).get("name")
    ev_at = ev.get("created_at") or ""
    if label == "human:decided" and ev_at and ev_at >= req_at:
        raise SystemExit(0)

if req_id is not None:
    print(req_id)
PY
)"
  if [[ -n "$REUSED_ID" ]]; then
    echo "Decision request already open on $REPO#$ISSUE (reused=true, comment_id=$REUSED_ID)"
    exit 0
  fi
fi

RESOLVED="$(resolve_config "${CONFIG:-.relentless/config.json}" "$REPO" || true)"  # intentional fail-soft
CONFIG="${RESOLVED:-}"

gh issue comment "$ISSUE" --repo "$REPO" --body-file "$BODY_FILE"

# A new question after a completed decision must not inherit its decided label.
gate_args=(--add-label "human:pending")
if jq -e 'any(.labels[]?; .name == "human:decided")' <<<"$ISSUE_JSON" >/dev/null; then
  gate_args+=(--remove-label "human:decided")
fi
gh issue edit "$ISSUE" --repo "$REPO" "${gate_args[@]}"
# Exactly one state:* — blocked
set_issue_state "$REPO" "$ISSUE" "state:blocked"

if [[ -n "$CONFIG" && -f "$CONFIG" ]]; then
  DECIDER_GH="$(jq -r '.decider.github // empty' "$CONFIG")"
  if [[ -n "$DECIDER_GH" ]]; then
    gh issue edit "$ISSUE" --repo "$REPO" --add-assignee "$DECIDER_GH" 2>/dev/null || true  # intentional fail-soft
  fi
fi

if ! grep -qiE 'docs/decisions/adr/|Proposed ADR' "$BODY_FILE"; then
  echo "tip: for durable architecture/product choices, draft a proposed ADR (new-adr.sh) and mention it in the request body" >&2
fi

echo "Decision requested on $REPO#$ISSUE (human:pending + state:blocked; other state:* removed)"
