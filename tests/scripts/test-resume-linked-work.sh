#!/usr/bin/env bash
# After human:decided, a resumed run lists sub-issues, linked pull requests,
# and the recorded plan checklist. Opening a sub-issue or pull request that
# already exists returns that work instead of creating another. A branch named
# <type>/<n>-<slug> puts Closes #n in the pull request body.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

STATE="$TMP/state"
GH_LOG="$TMP/gh.log"
export STATE GH_LOG
mkdir -p "$TMP/bin"

cat >"$TMP/bin/gh" <<'PY'
#!/usr/bin/env python3
import json, os, sys

state = os.environ["GH_STATE"]
log_path = os.environ.get("GH_LOG", "")
args = sys.argv[1:]

def record():
    if not log_path:
        return
    with open(log_path, "a") as fh:
        fh.write(" ".join(args) + "\n")

def load(name, default):
    path = os.path.join(state, name)
    if not os.path.exists(path):
        return default
    with open(path) as fh:
        return json.load(fh)

def save(name, data):
    with open(os.path.join(state, name), "w") as fh:
        json.dump(data, fh)

record()

VALUE = {
    "-X", "--method", "--jq", "-f", "-F", "--input", "-H", "--header",
    "--body", "--body-file", "--repo", "--title", "--head", "--base",
    "--state", "--limit", "--json", "--name", "--milestone", "--label",
}

def parse(argv):
    flags = {}
    positionals = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in VALUE:
            flags.setdefault(a, []).append(argv[i + 1] if i + 1 < len(argv) else "")
            i += 2
            continue
        if a.startswith("--") and "=" in a:
            k, v = a.split("=", 1)
            flags.setdefault(k, []).append(v)
            i += 1
            continue
        if a.startswith("-"):
            flags.setdefault(a, []).append("")
            i += 1
            continue
        positionals.append(a)
        i += 1
    return positionals, flags

def emit(data, jq_expr):
    raw = json.dumps(data)
    if not jq_expr:
        sys.stdout.write(raw + "\n")
        return 0
    import subprocess
    proc = subprocess.run(
        ["jq", "-r", jq_expr],
        input=raw.encode(),
        stdout=subprocess.PIPE,
    )
    sys.stdout.buffer.write(proc.stdout)
    return proc.returncode

def one(flags, name):
    vals = flags.get(name) or []
    return vals[0] if vals else ""

def issue_obj(num):
    issues = load("issues.json", {})
    return issues.get(str(num))

def api(positionals, flags):
    path = ""
    for pos in positionals:
        if "repos/" in pos:
            path = pos.split("?", 1)[0].lstrip("/")
            break
    method = (one(flags, "-X") or one(flags, "--method") or "GET").upper()
    jq_expr = one(flags, "--jq")
    parts = path.split("/")
    # repos/owner/name/issues/N[/rest]
    if len(parts) < 5 or parts[0] != "repos" or parts[3] != "issues":
        sys.stderr.write("unexpected api path: %s\n" % path)
        return 1
    number = parts[4]
    rest = parts[5] if len(parts) > 5 else ""
    if rest == "sub_issues" and method == "GET":
        subs = load("subs.json", {})
        out = []
        for child in subs.get(number, []):
            obj = issue_obj(child)
            if obj is not None:
                out.append(obj)
        return emit(out, jq_expr)
    if rest == "sub_issues" and method == "POST":
        payload = json.loads(sys.stdin.read() or "{}")
        sid = payload.get("sub_issue_id")
        issues = load("issues.json", {})
        child = None
        for obj in issues.values():
            if obj.get("id") == sid:
                child = obj
                break
        if child is None:
            sys.stderr.write("unknown sub_issue_id\n")
            return 1
        subs = load("subs.json", {})
        lst = subs.setdefault(number, [])
        if child["number"] not in lst:
            lst.append(child["number"])
            save("subs.json", subs)
        return emit(child, jq_expr)
    if rest == "comments" and method == "GET":
        comments = load("comments.json", {})
        return emit(comments.get(number, []), jq_expr)
    if rest == "timeline" and method == "GET":
        timeline = load("timeline.json", {})
        return emit(timeline.get(number, []), jq_expr)
    if rest == "" and method == "GET":
        obj = issue_obj(number)
        if obj is None:
            sys.stderr.write("missing issue #%s\n" % number)
            return 1
        return emit(obj, jq_expr)
    if rest == "" and method == "PATCH":
        obj = issue_obj(number)
        if obj is None:
            sys.stderr.write("missing issue #%s\n" % number)
            return 1
        payload = json.loads(sys.stdin.read() or "{}")
        if "body" in payload:
            obj["body"] = payload["body"]
        issues = load("issues.json", {})
        issues[str(number)] = obj
        save("issues.json", issues)
        return emit(obj, jq_expr)
    sys.stderr.write("unexpected api %s %s\n" % (method, path))
    return 1

def issue_comment(positionals, flags):
    number = ""
    for pos in positionals:
        if pos.isdigit():
            number = pos
            break
    body_path = one(flags, "--body-file")
    body = ""
    if body_path:
        with open(body_path) as fh:
            body = fh.read()
    comments = load("comments.json", {})
    lst = comments.setdefault(number, [])
    lst.append({
        "created_at": "2026-06-01T00:00:%02dZ" % len(lst),
        "body": body,
    })
    save("comments.json", comments)
    return 0

def issue_create(flags):
    nxt = load("next.json", {"issue": 1, "pr": 1})
    number = int(nxt["issue"])
    nxt["issue"] = number + 1
    save("next.json", nxt)
    title = one(flags, "--title")
    body = one(flags, "--body")
    body_path = one(flags, "--body-file")
    if body_path:
        with open(body_path) as fh:
            body = fh.read()
    issues = load("issues.json", {})
    issues[str(number)] = {
        "id": 1000 + number,
        "number": number,
        "title": title,
        "state": "open",
        "html_url": "https://github.com/o/r/issues/%s" % number,
        "body": body,
        "labels": [{"name": "state:todo"}],
        "milestone": None,
    }
    save("issues.json", issues)
    sys.stdout.write(issues[str(number)]["html_url"] + "\n")
    return 0

def pr_list(flags):
    want = one(flags, "--state") or "open"
    head = one(flags, "--head")
    limit = int(one(flags, "--limit") or "100")
    out = []
    for pr in load("prs.json", []):
        st = str(pr.get("state", "")).lower()
        if want.lower() == "open" and st != "open":
            continue
        if want.lower() == "closed" and st not in ("closed", "merged"):
            continue
        if want.lower() not in ("open", "closed", "all") and st != want.lower():
            continue
        if head and pr.get("headRefName") != head:
            continue
        out.append(pr)
        if len(out) >= limit:
            break
    sys.stdout.write(json.dumps(out) + "\n")
    return 0

def pr_create(flags):
    body = one(flags, "--body")
    body_path = one(flags, "--body-file")
    if body_path:
        with open(body_path) as fh:
            body = fh.read()
    with open(os.path.join(state, "last-pr-body.txt"), "w") as fh:
        fh.write(body)
    head = one(flags, "--head")
    title = one(flags, "--title")
    mode = os.environ.get("GH_PR_CREATE_FAIL", "")
    nxt = load("next.json", {"issue": 1, "pr": 1})
    number = int(nxt["pr"])
    pr = {
        "number": number,
        "title": title,
        "state": "OPEN",
        "body": body,
        "headRefName": head,
        "url": "https://github.com/o/r/pull/%s" % number,
    }
    if mode == "error":
        sys.stderr.write("create failed\n")
        return 1
    nxt["pr"] = number + 1
    save("next.json", nxt)
    prs = load("prs.json", [])
    prs.append(pr)
    save("prs.json", prs)
    if mode == "exists":
        sys.stderr.write("a pull request already exists\n")
        return 1
    sys.stdout.write(pr["url"] + "\n")
    return 0

positionals, flags = parse(args)
if not positionals:
    sys.stderr.write("missing gh command\n")
    sys.exit(1)
cmd = positionals[0]
rc = 1
if cmd == "api":
    rc = api(positionals, flags)
elif cmd == "issue" and len(positionals) > 1 and positionals[1] == "comment":
    rc = issue_comment(positionals, flags)
elif cmd == "issue" and len(positionals) > 1 and positionals[1] == "create":
    rc = issue_create(flags)
elif cmd == "pr" and len(positionals) > 1 and positionals[1] == "list":
    rc = pr_list(flags)
elif cmd == "pr" and len(positionals) > 1 and positionals[1] == "create":
    rc = pr_create(flags)
else:
    sys.stderr.write("unexpected gh: %s\n" % " ".join(args))
    rc = 99
sys.exit(rc)
PY
chmod +x "$TMP/bin/gh"

require_stub_gh() {
  local got
  got="$(PATH="$TMP/bin:$PATH" command -v gh 2>/dev/null || true)"
  if [[ "$got" != "$TMP/bin/gh" ]]; then
    bad "gh on PATH is '${got:-missing}', not stub $TMP/bin/gh"
    return 1
  fi
  return 0
}

seed() {
  rm -rf "$STATE"
  mkdir -p "$STATE"
  GH_STATE="$STATE" python3 - <<'PY'
import json, os
state = os.environ["GH_STATE"]

def put(name, data):
    with open(os.path.join(state, name), "w") as fh:
        json.dump(data, fh)

put("next.json", {"issue": 6, "pr": 12})
put("issues.json", {
    "4": {
        "id": 1004, "number": 4, "title": "Resume the goal", "state": "open",
        "html_url": "https://github.com/o/r/issues/4",
        "labels": [{"name": "human:decided"}, {"name": "state:todo"}],
        "milestone": None,
    },
    "5": {
        "id": 1005, "number": 5, "title": "feat: keep the session", "state": "open",
        "html_url": "https://github.com/o/r/issues/5",
        "labels": [{"name": "state:todo"}, {"name": "enhancement"}],
        "milestone": None,
    },
})
put("subs.json", {"4": [5]})
put("comments.json", {
    "4": [{
        "created_at": "2026-05-01T00:00:00Z",
        "body": "Option 1 is the decision.\n\n<!-- relentless:author=human decider=\"decider\" -->\n",
    }],
})
put("prs.json", [
    {
        "number": 6, "title": "feat: resume", "state": "OPEN",
        "body": "Closes #4\n", "headRefName": "feat/4-resume",
        "url": "https://github.com/o/r/pull/6",
    },
    {
        "number": 10, "title": "scratch notes", "state": "OPEN",
        "body": "see notes\n", "headRefName": "scratch",
        "url": "https://github.com/o/r/pull/10",
    },
    {
        "number": 3, "title": "old cookie", "state": "MERGED",
        "body": "Closes #11\n", "headRefName": "feat/11-old",
        "url": "https://github.com/o/r/pull/3",
    },
])
put("timeline.json", {
    "4": [
        {
            "event": "cross-referenced",
            "source": {"issue": {
                "number": 10, "title": "scratch notes", "state": "open",
                "html_url": "https://github.com/o/r/pull/10",
                "pull_request": {"url": "https://api.github.com/repos/o/r/pulls/10"},
            }},
        },
        {
            "event": "cross-referenced",
            "source": {"issue": {
                "number": 8, "title": "linked from the timeline", "state": "open",
                "html_url": "https://github.com/o/r/pull/8",
                "pull_request": {"url": "https://api.github.com/repos/o/r/pulls/8"},
            }},
        },
    ],
})
PY
  : >"$GH_LOG"
}

run_sh() { # script args...
  PATH="$TMP/bin:$PATH" GH_STATE="$STATE" GH_LOG="$GH_LOG" \
    bash "$ROOT/core/scripts/$1" "${@:2}"
}

log_count() {
  local n
  n="$(grep -c -F -- "$1" "$GH_LOG" || true)"
  printf '%s' "$n" | tr -d '[:space:]'
}

body_file="$TMP/body.md"
printf '%s\n' "body" >"$body_file"

if ! require_stub_gh; then
  echo "pass=$PASS fail=$FAIL"
  exit 1
fi

# The resumed issue already carries human:decided. The checklist, sub-issue,
# and linked pull requests are what list-linked-work must surface.
seed
if grep -q 'human:decided' "$STATE/issues.json"; then
  ok
else
  bad "fixture issue is missing human:decided"
fi
plan_out="$(run_sh record-plan.sh --repo o/r --issue 4 \
  --item "feat: keep the session" \
  --item "- [ ] feat: add the checklist" 2>"$TMP/plan.err")"
plan_rc=$?
if [[ "$plan_rc" -eq 0 && "$plan_out" == *"plan recorded on #4"* && "$(log_count "issue comment")" -eq 1 ]]; then
  ok
else
  bad "record plan rc=$plan_rc out=$plan_out err=$(cat "$TMP/plan.err") log=$(cat "$GH_LOG")"
fi
: >"$GH_LOG"
again="$(run_sh record-plan.sh --repo o/r --issue 4 \
  --item "feat: keep the session" \
  --item "- [ ] feat: add the checklist" 2>"$TMP/again.err")"
again_rc=$?
if [[ "$again_rc" -eq 0 && "$again" == *"plan unchanged on #4"* && "$(log_count "issue comment")" -eq 0 ]]; then
  ok
else
  bad "same plan posted again rc=$again_rc out=$again log=$(cat "$GH_LOG")"
fi

list_out="$(run_sh list-linked-work.sh --repo o/r --issue 4 2>"$TMP/list.err")"
list_rc=$?
if [[ "$list_rc" -eq 0 \
  && "$list_out" == *"sub-issues 1"* \
  && "$list_out" == *"5	open	feat: keep the session	https://github.com/o/r/issues/5"* \
  && "$list_out" == *"pull-requests 3"* \
  && "$list_out" == *"6	open	feat/4-resume	https://github.com/o/r/pull/6"* \
  && "$list_out" == *"8	open		https://github.com/o/r/pull/8"* \
  && "$list_out" == *"10	open	scratch	https://github.com/o/r/pull/10"* \
  && "$list_out" == *"plan 2"* \
  && "$list_out" == *"- [ ] feat: keep the session"* \
  && "$list_out" == *"- [ ] feat: add the checklist"* \
  && "$list_out" != *"Option 1 is the decision."* \
  && "$list_out" != *"OPEN"* ]]; then
  ok
else
  bad "list-linked-work missed resumed work rc=$list_rc err=$(cat "$TMP/list.err") out<<$list_out>>"
fi

json_out="$(run_sh list-linked-work.sh --repo o/r --issue 4 --json 2>"$TMP/json.err")"
json_rc=$?
json_ok="$(printf '%s' "$json_out" | jq -e '
  .issue == 4
  and (.sub_issues | map(.number) == [5])
  and (.pull_requests | map(.number) == [6, 8, 10])
  and (.plan == ["- [ ] feat: keep the session", "- [ ] feat: add the checklist"])
' >/dev/null && echo yes || echo no)"
if [[ "$json_rc" -eq 0 && "$json_ok" == "yes" ]]; then
  ok
else
  bad "list --json rc=$json_rc out=$json_out err=$(cat "$TMP/json.err")"
fi

# Idempotent sub-issue helpers.
: >"$GH_LOG"
exist_out="$(run_sh create-issue.sh --repo o/r --title "feat: keep the session" \
  --parent 4 --body-file "$body_file" --type enhancement 2>"$TMP/sub.err")"
exist_rc=$?
if [[ "$exist_rc" -eq 0 && "$exist_out" == *"https://github.com/o/r/issues/5"* \
  && "$exist_out" == *"existing: #5 sub-issue of #4"* \
  && "$(log_count "issue create")" -eq 0 ]]; then
  ok
else
  bad "existing sub-issue was recreated rc=$exist_rc out=$exist_out log=$(cat "$GH_LOG")"
fi

: >"$GH_LOG"
link_out="$(run_sh add-sub-issue.sh --repo o/r --parent 4 --child 5 2>"$TMP/link.err")"
link_rc=$?
if [[ "$link_rc" -eq 0 && "$link_out" == *"already a sub-issue of #4"* && "$(log_count " -X POST")" -eq 0 ]]; then
  ok
else
  bad "add-sub-issue posted again rc=$link_rc out=$link_out log=$(cat "$GH_LOG")"
fi

: >"$GH_LOG"
new_out="$(run_sh create-issue.sh --repo o/r --title "feat: add the checklist" \
  --parent 4 --body-file "$body_file" --type enhancement 2>"$TMP/new.err")"
new_rc=$?
if [[ "$new_rc" -eq 0 && "$new_out" == *"https://github.com/o/r/issues/6"* \
  && "$(log_count "issue create")" -eq 1 && "$(log_count " -X POST")" -eq 1 ]]; then
  ok
else
  bad "new sub-issue rc=$new_rc out=$new_out log=$(cat "$GH_LOG") err=$(cat "$TMP/new.err")"
fi
: >"$GH_LOG"
new_again="$(run_sh create-issue.sh --repo o/r --title "feat: add the checklist" \
  --parent 4 --body-file "$body_file" --type enhancement 2>"$TMP/new2.err")"
new_again_rc=$?
if [[ "$new_again_rc" -eq 0 && "$new_again" == *"existing: #6 sub-issue of #4"* \
  && "$(log_count "issue create")" -eq 0 ]]; then
  ok
else
  bad "second create of the new sub-issue rc=$new_again_rc out=$new_again log=$(cat "$GH_LOG")"
fi

# Opening a PR twice returns the open one. A merged PR does not block a new one.
seed
: >"$GH_LOG"
same_out="$(run_sh open-pr.sh --repo o/r --head feat/4-resume 2>"$TMP/same.err")"
same_rc=$?
if [[ "$same_rc" -eq 0 && "$same_out" == *"existing"* \
  && "$same_out" == *"https://github.com/o/r/pull/6"* \
  && "$(log_count "pr create")" -eq 0 ]]; then
  ok
else
  bad "same head did not return the open PR rc=$same_rc out=$same_out log=$(cat "$GH_LOG") err=$(cat "$TMP/same.err")"
fi

: >"$GH_LOG"
other_out="$(run_sh open-pr.sh --repo o/r --issue 4 --head brand-new --title "other" 2>"$TMP/other.err")"
other_rc=$?
if [[ "$other_rc" -eq 0 && "$other_out" == *"existing"* \
  && "$other_out" == *"https://github.com/o/r/pull/6"* \
  && "$(log_count "pr create")" -eq 0 ]]; then
  ok
else
  bad "second issue PR was created rc=$other_rc out=$other_out log=$(cat "$GH_LOG")"
fi

printf '%s\n' "Closes #90" >"$TMP/ninety.md"
: >"$GH_LOG"
cookie_out="$(run_sh open-pr.sh --repo o/r --head fix/9-cookie --title "feat: cookie" \
  --body-file "$TMP/ninety.md" --base develop 2>"$TMP/cookie.err")"
cookie_rc=$?
cookie_body="$(cat "$STATE/last-pr-body.txt" 2>/dev/null || true)"
cookie_n="$(grep -o -E '(^|[^[:alnum:]_])Closes #9([^[:digit:]]|$)' "$STATE/last-pr-body.txt" | wc -l | tr -d '[:space:]')"
if [[ "$cookie_rc" -eq 0 && "$cookie_out" == "https://github.com/o/r/pull/12" \
  && "$cookie_body" == *"Closes #90"* && "$cookie_n" -eq 1 \
  && "$(log_count "pr create")" -eq 1 && "$(log_count "--base develop")" -eq 1 ]]; then
  ok
else
  bad "Closes #9 missing rc=$cookie_rc out=$cookie_out n=$cookie_n body<<$cookie_body>> log=$(cat "$GH_LOG") err=$(cat "$TMP/cookie.err")"
fi
: >"$GH_LOG"
cookie2="$(run_sh open-pr.sh --repo o/r --head fix/9-cookie --title "feat: cookie" 2>"$TMP/cookie2.err")"
cookie2_rc=$?
if [[ "$cookie2_rc" -eq 0 && "$cookie2" == *"existing"* \
  && "$cookie2" == *"https://github.com/o/r/pull/12"* \
  && "$(log_count "pr create")" -eq 0 ]]; then
  ok
else
  bad "second open created a duplicate rc=$cookie2_rc out=$cookie2 log=$(cat "$GH_LOG")"
fi

printf '%s\n' $'Summary\n\nCloses #21' >"$TMP/twentyone.md"
: >"$GH_LOG"
done_out="$(run_sh open-pr.sh --repo o/r --head feat/21-done --title "done" \
  --body-file "$TMP/twentyone.md" 2>"$TMP/done.err")"
done_rc=$?
done_n="$(grep -o 'Closes #21' "$STATE/last-pr-body.txt" | wc -l | tr -d '[:space:]')"
if [[ "$done_rc" -eq 0 && "$done_n" -eq 1 && "$(log_count "--base main")" -eq 1 ]]; then
  ok
else
  bad "Closes #21 duplicated or base wrong rc=$done_rc n=$done_n out=$done_out body<<$(cat "$STATE/last-pr-body.txt")>> log=$(cat "$GH_LOG")"
fi

: >"$GH_LOG"
notes_out="$(run_sh open-pr.sh --repo o/r --head docs/notes --title "Notes" \
  --body "No close keyword." 2>"$TMP/notes.err")"
notes_rc=$?
notes_body="$(cat "$STATE/last-pr-body.txt" 2>/dev/null || true)"
if [[ "$notes_rc" -eq 0 && "$notes_body" != *"Closes #"* && "$(log_count "--base main")" -eq 1 ]]; then
  ok
else
  bad "branch without an issue number gained Closes rc=$notes_rc body<<$notes_body>> log=$(cat "$GH_LOG")"
fi
notes_url="$(printf '%s\n' "$notes_out" | tail -n 1)"
: >"$GH_LOG"
notes2="$(run_sh open-pr.sh --repo o/r --head docs/notes 2>"$TMP/notes2.err")"
notes2_rc=$?
if [[ "$notes2_rc" -eq 0 && "$notes2" == *"existing"* && "$notes2" == *"$notes_url"* \
  && "$(log_count "pr create")" -eq 0 ]]; then
  ok
else
  bad "second notes PR rc=$notes2_rc out=$notes2 log=$(cat "$GH_LOG")"
fi

: >"$GH_LOG"
bad_out="$(run_sh open-pr.sh --repo o/r --issue 3 --head fix/9-cookie --title "nope" 2>"$TMP/bad.err")"
bad_rc=$?
if [[ "$bad_rc" -eq 2 && "$(log_count "pr create")" -eq 0 ]]; then
  ok
else
  bad "mismatched issue and branch rc=$bad_rc out=$bad_out err=$(cat "$TMP/bad.err") log=$(cat "$GH_LOG")"
fi

# A merged pull request stays visible and does not block a new open one.
merged_out="$(run_sh list-linked-work.sh --repo o/r --issue 11 2>"$TMP/merged.err")"
merged_rc=$?
if [[ "$merged_rc" -eq 0 && "$merged_out" == *"3	merged	feat/11-old	https://github.com/o/r/pull/3"* \
  && "$merged_out" == *"pull-requests 1"* ]]; then
  ok
else
  bad "merged PR not listed rc=$merged_rc out<<$merged_out>>"
fi
: >"$GH_LOG"
fresh_out="$(run_sh open-pr.sh --repo o/r --issue 11 --head feat/11-new --title "again" 2>"$TMP/fresh.err")"
fresh_rc=$?
if [[ "$fresh_rc" -eq 0 && "$fresh_out" != *"existing"* && "$fresh_out" == https://github.com/o/r/pull/* \
  && "$(log_count "pr create")" -eq 1 \
  && "$(grep -c -F 'Closes #11' "$STATE/last-pr-body.txt" || true)" -eq 1 ]]; then
  ok
else
  bad "merged PR blocked a new one rc=$fresh_rc out=$fresh_out body<<$(cat "$STATE/last-pr-body.txt")>> log=$(cat "$GH_LOG")"
fi

# Create that fails because the PR landed anyway still returns that PR.
seed
: >"$GH_LOG"
export GH_PR_CREATE_FAIL=exists
race_out="$(run_sh open-pr.sh --repo o/r --head feat/15-race --title "race" --issue 15 2>"$TMP/race.err")"
race_rc=$?
unset GH_PR_CREATE_FAIL
if [[ "$race_rc" -eq 0 && "$race_out" == *"existing"* \
  && "$race_out" == *"https://github.com/o/r/pull/12"* \
  && "$(log_count "pr create")" -eq 1 \
  && "$(grep -c -F 'Closes #15' "$STATE/last-pr-body.txt" || true)" -eq 1 ]]; then
  ok
else
  bad "create failure did not return the existing PR rc=$race_rc out=$race_out err=$(cat "$TMP/race.err") log=$(cat "$GH_LOG")"
fi

seed
: >"$GH_LOG"
export GH_PR_CREATE_FAIL=error
err_out="$(run_sh open-pr.sh --repo o/r --head feat/16-nope --title "nope" --issue 16 2>"$TMP/errcreate.err")"
err_rc=$?
unset GH_PR_CREATE_FAIL
if [[ "$err_rc" -ne 0 && "$err_out" != *"existing"* && "$(cat "$TMP/errcreate.err")" == *"create failed"* ]]; then
  ok
else
  bad "hard create failure was hidden rc=$err_rc out=$err_out err=$(cat "$TMP/errcreate.err")"
fi

# A later checklist comment is the one a resumed run reads.
seed
run_sh record-plan.sh --repo o/r --issue 4 --item "feat: keep the session" >/dev/null
run_sh record-plan.sh --repo o/r --issue 4 --item "- [x] feat: keep the session" >/dev/null
latest="$(run_sh list-linked-work.sh --repo o/r --issue 4)"
if [[ "$latest" == *"plan 1"* && "$latest" == *"- [x] feat: keep the session"* \
  && "$latest" != *"- [ ] feat: keep the session"* ]]; then
  ok
else
  bad "latest plan checklist was not the one listed out<<$latest>>"
fi

if bash "$ROOT/tests/scripts/test-complete-issue.sh"; then
  ok
else
  bad "no-code completion regression failed"
fi

if bash "$ROOT/tests/scripts/test-reconcile-issue.sh"; then
  ok
else
  bad "issue and epic reconciliation regression failed"
fi

echo "pass=$PASS fail=$FAIL"
[[ $FAIL -eq 0 ]]
