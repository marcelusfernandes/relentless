"""Recognize explicit choices in Cloud decision requests. Never infer an answer."""
import re
from textwrap import dedent


OPTIONS = re.compile(r"^#{2,4} +Options(?: +\([^()\n]+\))?:? *$", re.I)
RECOMMENDATION = re.compile(r"^#{2,4} +Recommendation:? *$", re.I)
ITEM = re.compile(r"^(?:#{2,5} +)?([1-9]\d?)[.)] +(.+)$")
RESUME = re.compile(r"^\*\*To resume:\*\* .*`continue`.*`human:decided`", re.I)


def parse_options(body: str) -> list[dict]:
    lines = body.splitlines()
    # A sample template in a code block is not an actionable request.
    if any(line.lstrip().startswith(("```", "~~~")) for line in lines):
        return []
    sections = [n for n, line in enumerate(lines) if OPTIONS.fullmatch(line)]
    resumes = [line for line in lines if RESUME.match(line)]
    if resumes:
        if sections or len(resumes) != 1 or "**Run stopped before it finished:" not in body:
            return []
        return [dict(key="continue", title="Continuar execução", detail="", recommended=False)]
    if len(sections) != 1:
        return []

    choices = []
    recommended = None
    for n in range(sections[0] + 1, len(lines)):
        line = lines[n].rstrip()
        match = ITEM.fullmatch(line)
        if match:
            key, text = match.groups()
            if key != str(len(choices) + 1):
                return []
            title, detail = text, ""
            if text.startswith("**"):
                title, end, detail = text[2:].partition("**")
                if not end:
                    return []
            title = title.strip().rstrip(":")
            if not title or len(title) > 300:
                return []
            choices.append(dict(key=key, title=title, detail=detail.lstrip(" :—–-"),
                                recommended=False, lines=[]))
        elif RECOMMENDATION.fullmatch(line):
            pick = re.match(r"^\s*(?:\*\*)?Option +([1-9]\d?)\b", "\n".join(lines[n+1:]), re.I)
            recommended = pick[1] if pick else None
            break
        elif line.startswith("#") or line.startswith("<!--") or line == "---":
            break
        elif line.strip():
            if not choices or re.match(r"^(?:[-+*] +)?(?:\*\*)?(?:Option +)?\d+[.):]", line, re.I):
                return []
            choices[-1]["lines"].append(line)

    if len(choices) < 2:
        return []
    for choice in choices:
        choice["recommended"] = choice["key"] == recommended
        rest = dedent("\n".join(choice.pop("lines")))
        choice["detail"] = (choice["detail"] + "\n" + rest).strip()
    return choices
