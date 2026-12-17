#!/usr/bin/env bash
# review-gates.sh — gates for state:review, approval evidence, QA, and fix rounds.
# Callers source lib/common.sh first. External check names and comment text are data.
# A changes_requested verdict may send the implementer back this many times.
# The next one asks for a decision.
MAX_REVIEW_FIX_ROUNDS=2
# Fix passes for red CI on one pull request, whatever the failing checks were.
MAX_CI_FIX_PASSES=3

AUTHOR_MARKER='<!-- relentless:author=agent -->'
VERDICT_MARKER_RE='<!-- relentless:review-verdict verdict="(approved|changes_requested)" sha="([0-9a-fA-F]{40})" -->'
CI_FIX_MARKER_RE='<!-- relentless:ci-fix-pass sha="([0-9a-fA-F]{40})" checks="([^"[:space:]<>]*)" -->'
REVIEW_CHECKS_MARKER_RE='<!-- relentless:review-checks sha="([0-9a-fA-F]{40})" status="(passed|failed|missing)" -->'

# Comment bodies separated by ASCII RS, so a multi-line body stays one record.
comment_bodies() {
  local json="$1"
  jq -r '.[]? | select(type == "object") | (.body // "") | gsub("\u001e"; " ") | . + "\u001e"' <<<"$json" 2>/dev/null || true  # intentional fail-soft: a non-comment payload is no evidence
}

# The comment line the scripts write immediately after the author marker.
structural_marker() {
  local body="$1"
  printf '%s\n' "$body" | awk '
    seen && $0 ~ /^[[:space:]]*$/ { next }
    seen {
      if ($0 ~ /^[[:space:]]*<!-- relentless:[^[:cntrl:]]*-->[[:space:]]*$/) print
      exit
    }
    {
      i = index($0, "<!-- relentless:author=agent -->")
      if (i > 0) seen = 1
    }
  '
}

require_open_pr_for_review() {
  local repo="$1" issue="$2" json="" rc=0 found=""
  [[ "$issue" =~ ^[0-9]+$ ]] || {
    echo "error: set-state state:review refused: issue must be a number. Nothing was changed." >&2
    exit 1
  }
  set +e
  json="$(gh pr list --repo "$repo" --state open --limit 100 --json number,body,state,headRefOid 2>/dev/null)"
  rc=$?
  set -e
  if [[ $rc -ne 0 || -z "$json" ]]; then
    echo "error: set-state state:review refused: the open pull requests could not be read from GitHub. Nothing was changed." >&2
    exit 1
  fi
  found="$(jq -r --argjson n "$issue" '
    def closes:
      ((.body // "") | test("(?i)(close[sd]?|fix(e[sd])?|resolve[sd]?)[[:space:]]+#" + ($n | tostring) + "([^0-9]|$)"));
    if type != "array" then 0
    else
      [ .[]
        | select((.state // "") | test("(?i)^open$"))
        | select((.headRefOid // "") | test("(?i)^[0-9a-f]{40}$"))
        | select((.number == $n) or closes)
      ] | length
    end
  ' <<<"$json" 2>/dev/null || echo 0)"
  if [[ "$found" == "0" || -z "$found" ]]; then
    echo "error: set-state state:review refused: GitHub shows no open pull request that closes #${issue}. Open a pull request first. Nothing was changed." >&2
    exit 1
  fi
}

# 0 when layers.qa is true. A missing config is off. No layers object is on.
qa_layer_on() {
  local cfg="${1:-}"
  if [[ -z "$cfg" ]]; then
    if [[ -n "${WORKDIR:-}" && -f "${WORKDIR}/.relentless/config.json" ]]; then
      cfg="${WORKDIR}/.relentless/config.json"
    else
      cfg="$(resolve_config ".relentless/config.json" || true)"  # intentional fail-soft: no config means the layer is off
    fi
  fi
  [[ -n "$cfg" && -f "$cfg" ]] || return 1
  layer_enabled qa "$cfg"
}

# Prints the QA section body (no heading). Empty when the heading is absent.
qa_section_text() {
  local body="$1"
  printf '%s\n' "$body" | awk '
    /^## QA \/ dogfood result[[:space:]]*$/ { grab = 1; next }
    grab && /^## / { exit }
    grab { print }
  '
}

# 0 when the section is filled and not a failure. 1 with a reason on stdout otherwise.
qa_review_block() {
  local body="$1" text="" stripped=""
  text="$(qa_section_text "$body")"
  stripped="$(printf '%s\n' "$text" | sed 's/<!--[^>]*-->//g' | tr -d '\r')"
  stripped="$(printf '%s\n' "$stripped" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | sed '/^$/d')"
  if [[ -z "$stripped" ]]; then
    printf '%s\n' "qa_required: the QA section is missing or empty"
    return 1
  fi
  if printf '%s\n' "$stripped" | grep -qiE '^[[:space:][:punct:]_*]*pending[[:space:][:punct:]_*]*$'; then
    printf '%s\n' "qa_required: the QA section is still pending"
    return 1
  fi
  if printf '%s\n' "$stripped" | grep -qiE '^[[:space:]_*]*(status|result|pass / fail)[: ]+[_*]*(fail|failed|failing)\b'; then
    printf '%s\n' "qa_required: the QA result is failing"
    return 1
  fi
  if printf '%s\n' "$stripped" | grep -qiE '^[[:space:]_*]*(fail|failed|failing)[[:space:]_*]*$'; then
    printf '%s\n' "qa_required: the QA result is failing"
    return 1
  fi
  return 0
}

require_qa_before_review() {
  local repo="$1" pr="$2" cfg="${3:-}" body="" rc=0 why=""
  qa_layer_on "$cfg" || return 0
  set +e
  body="$(gh pr view "$pr" --repo "$repo" --json body -q .body 2>/dev/null)"
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    echo "error: qa_required: the pull request body could not be read. Review did not start." >&2
    exit 1
  fi
  if [[ "$body" == "null" ]]; then
    body=""
  fi
  if ! why="$(qa_review_block "$body")"; then
    echo "error: ${why}. Run QA and put a passing result in the pull request body before review." >&2
    exit 1
  fi
}

# passed | failed | missing on stdout.
test_evidence_status() {
  local repo="$1" pr="$2" sha="$3" checks="" comments="" rc=0 marker="" msha="" mstatus=""
  local failed=0 passed=0 saw_test=0
  sha="$(printf '%s' "$sha" | tr 'A-F' 'a-f')"
  set +e
  checks="$(gh api "repos/${repo}/commits/${sha}/check-runs?per_page=100" 2>/dev/null)"
  rc=$?
  set -e
  if [[ $rc -eq 0 && -n "$checks" ]]; then
    saw_test="$(jq -r --arg sha "$sha" '
      def testname: (.name // "") | test("(?i)(^|[^a-z])(tests?|pytest|unittest|jest|vitest|mocha|ava|ctest|gotest|cargo)([^a-z]|$)|relentless-ci");
      def onsha: ((.head_sha // "") == "" or ((.head_sha // "") | explode | map(if . >= 65 and . <= 90 then . + 32 else . end) | implode) == $sha);
      [ .check_runs[]? | select(testname and onsha and .status == "completed") ] | length
    ' <<<"$checks" 2>/dev/null || echo 0)"
    failed="$(jq -r --arg sha "$sha" '
      def testname: (.name // "") | test("(?i)(^|[^a-z])(tests?|pytest|unittest|jest|vitest|mocha|ava|ctest|gotest|cargo)([^a-z]|$)|relentless-ci");
      def onsha: ((.head_sha // "") == "" or ((.head_sha // "") | explode | map(if . >= 65 and . <= 90 then . + 32 else . end) | implode) == $sha);
      def infra:
        (.conclusion == "startup_failure")
        or ((.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "cancelled" or .conclusion == "action_required" or .conclusion == "stale")
            and (((.output.title // "") + "\n" + (.output.summary // "")) | test("spending limit|account payments have failed|billing"; "i")));
      [ .check_runs[]?
        | select(testname and onsha and .status == "completed")
        | select(.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "cancelled" or .conclusion == "action_required" or .conclusion == "startup_failure" or .conclusion == "stale")
        | select(infra | not)
      ] | length
    ' <<<"$checks" 2>/dev/null || echo 0)"
    passed="$(jq -r --arg sha "$sha" '
      def testname: (.name // "") | test("(?i)(^|[^a-z])(tests?|pytest|unittest|jest|vitest|mocha|ava|ctest|gotest|cargo)([^a-z]|$)|relentless-ci");
      def onsha: ((.head_sha // "") == "" or ((.head_sha // "") | explode | map(if . >= 65 and . <= 90 then . + 32 else . end) | implode) == $sha);
      [ .check_runs[]? | select(testname and onsha and .status == "completed" and .conclusion == "success") ] | length
    ' <<<"$checks" 2>/dev/null || echo 0)"
  fi
  set +e
  comments="$(gh api "repos/${repo}/issues/${pr}/comments?per_page=100" 2>/dev/null)"
  rc=$?
  set -e
  if [[ $rc -eq 0 && -n "$comments" ]]; then
    while IFS= read -r -d $'\036' body || [[ -n "$body" ]]; do
      [[ -n "$body" ]] || continue
      marker="$(structural_marker "$body")"
      if [[ "$marker" =~ $REVIEW_CHECKS_MARKER_RE ]]; then
        msha="$(printf '%s' "${BASH_REMATCH[1]}" | tr 'A-F' 'a-f')"
        mstatus="${BASH_REMATCH[2]}"
        if [[ "$msha" == "$sha" ]]; then
          if [[ "$mstatus" == "failed" ]]; then
            printf '%s\n' failed
            return 0
          fi
          if [[ "$mstatus" == "passed" ]]; then
            passed=$((passed + 1))
          fi
        fi
      fi
    done < <(comment_bodies "$comments")
  fi
  if [[ "${failed:-0}" != "0" ]]; then
    printf '%s\n' failed
    return 0
  fi
  if [[ "${passed:-0}" != "0" ]]; then
    printf '%s\n' passed
    return 0
  fi
  if [[ "${saw_test:-0}" != "0" ]]; then
    # A completed test check that neither failed as code nor succeeded did not pass.
    printf '%s\n' missing
    return 0
  fi
  printf '%s\n' missing
}

is_js_test_config() {
  local base="$1"
  case "$base" in
    jest.config.*|vitest.config.*|vitest.workspace.*|vite.config.*|.mocharc*|ava.config.*|playwright.config.*|karma.conf.*|babel.config.*|.babelrc*)
      return 0 ;;
  esac
  return 1
}

# Prints one blocking reason, or nothing when the diff does not change how tests run.
# A comparable file (package.json scripts, checks, pytest sections, the Makefile
# test target) is safe only when that part is identical at the base and the head.
# Unreadable content is not that proof.
test_config_block_reason() {
  local repo="$1" pr="$2" files="" base_sha="" item_path="" item_prev="" item_status="" base=""
  local reason="" part_before="" part_after="" fetch_rc=0
  set +e
  files="$(gh api "repos/${repo}/pulls/${pr}/files?per_page=100" 2>/dev/null)"
  fetch_rc=$?
  set -e
  if [[ $fetch_rc -ne 0 || -z "$files" ]]; then
    printf '%s\n' "the changed files could not be read"
    return 0
  fi
  if ! printf '%s' "$files" | jq -e 'type == "array"' >/dev/null 2>&1; then
    printf '%s\n' "the changed files could not be read"
    return 0
  fi
  if [[ "$(jq 'length' <<<"$files")" -ge 100 ]]; then
    printf '%s\n' "the pull request changes too many files to check its test configuration"
    return 0
  fi
  reason="$(jq -r '
    def testpath: test("(^|/)(tests?|__tests__|spec)/|(^|/)test_[^/]*\\.py$|_test\\.(py|go)$|\\.(test|spec)\\.[cm]?[jt]sx?$");
    [ .[]? | . as $f
      | if ($f.status == "removed" and (($f.filename // "") | testpath))
          then "\($f.filename): the pull request deletes this test file"
        elif ($f.status == "renamed" and (($f.previous_filename // "") | testpath) and ((($f.filename // "") | testpath) | not))
          then "\($f.previous_filename): the pull request moves this test file out of the tests (\($f.filename))"
        else empty end
    ] | .[0] // ""
  ' <<<"$files")"
  if [[ -n "$reason" ]]; then
    printf '%s\n' "$reason"
    return 0
  fi
  while IFS=$'\t' read -r item_path item_prev item_status; do
    [[ -n "$item_path" || -n "$item_prev" ]] || continue
    for base in "$item_path" "$item_prev"; do
      [[ -n "$base" && "$base" != "null" ]] || continue
      case "${base##*/}" in
        conftest.py)
          printf '%s\n' "${base}: the pull request changes pytest conftest.py"
          return 0 ;;
        pytest.py|sitecustomize.py|usercustomize.py)
          if [[ "$base" != */* ]]; then
            printf '%s\n' "${base}: the pull request changes a module Python or pytest loads at startup"
            return 0
          fi ;;
      esac
      if is_js_test_config "${base##*/}"; then
        printf '%s\n' "${base}: the pull request changes a JavaScript test runner or transpiler configuration"
        return 0
      fi
      case "$base" in
        pytest.ini|.pytest.ini|tox.ini)
          printf '%s\n' "${base}: the pull request changes the pytest configuration"
          return 0 ;;
      esac
    done
  done < <(jq -r '.[]? | [(.filename // ""), (.previous_filename // ""), (.status // "")] | @tsv' <<<"$files")

  set +e
  base_sha="$(gh pr view "$pr" --repo "$repo" --json baseRefOid -q .baseRefOid 2>/dev/null)"
  fetch_rc=$?
  set -e
  base_sha="$(printf '%s' "$base_sha" | tr -d '\r\n')"
  if [[ $fetch_rc -ne 0 || ! "$base_sha" =~ ^[0-9a-fA-F]{40}$ ]]; then
    # Only matters when a comparable file changed. Detect that first.
    if jq -e '
      [ .[]? | .filename, .previous_filename | select(. != null and . != "")
        | select(. == ".relentless/config.json" or . == "pyproject.toml" or . == "setup.cfg"
            or . == "Makefile" or . == "makefile" or . == "GNUmakefile"
            or endswith("/package.json") or . == "package.json")
      ] | length > 0
    ' <<<"$files" >/dev/null; then
      printf '%s\n' "the base SHA could not be read, so a test-setup change is not proven safe"
      return 0
    fi
    return 0
  fi

  while IFS= read -r item_path; do
    [[ -n "$item_path" ]] || continue
    part_before=""
    part_after=""
    if ! part_before="$(test_config_part "$repo" "$item_path" "$base_sha")"; then
      printf '%s\n' "${item_path}: its test setup could not be read at the base, so the change is not proven safe"
      return 0
    fi
    if ! part_after="$(test_config_part "$repo" "$item_path" "$3")"; then
      printf '%s\n' "${item_path}: its test setup could not be read at the head, so the change is not proven safe"
      return 0
    fi
    if [[ "$part_before" != "$part_after" ]]; then
      printf '%s\n' "${item_path}: the pull request changes how its tests run"
      return 0
    fi
  done < <(jq -r '
    [ .[]? | .filename, .previous_filename | select(. != null and . != "") ] | unique | .[]
    | select(. == ".relentless/config.json" or . == "pyproject.toml" or . == "setup.cfg"
        or . == "Makefile" or . == "makefile" or . == "GNUmakefile"
        or . == "package.json" or endswith("/package.json"))
  ' <<<"$files")
}

# Prints the test-relevant part. Returns 1 when the read failed for a reason other than 404.
test_config_part() {
  local repo="$1" path="$2" ref="$3" raw="" err="" rc=0 tmp=""
  err="$(mktemp)"
  set +e
  raw="$(gh api -H "Accept: application/vnd.github.raw" "repos/${repo}/contents/${path}?ref=${ref}" 2>"$err")"
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    if grep -qiE '404|not found' "$err"; then
      rm -f "$err"
      printf '%s' ""
      return 0
    fi
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  tmp="$(mktemp)"
  printf '%s' "$raw" >"$tmp"
  case "$path" in
    .relentless/config.json)
      if ! jq -e . "$tmp" >/dev/null 2>&1; then
        printf 'unparsed:%s' "$raw"
      else
        jq -cS '.checks // null' "$tmp"
      fi
      ;;
    */package.json|package.json)
      if ! jq -e . "$tmp" >/dev/null 2>&1; then
        printf 'unparsed:%s' "$raw"
      else
        jq -cS '{scripts: .scripts, jest: .jest, vitest: .vitest, mocha: .mocha, ava: .ava, nyc: .nyc}' "$tmp"
      fi
      ;;
    pyproject.toml)
      awk '
        /^\[tool\.pytest/ { grab = 1 }
        grab && /^\[/ && $0 !~ /^\[tool\.pytest/ { grab = 0 }
        grab { print }
      ' "$tmp"
      ;;
    setup.cfg)
      awk '
        /^\[tool:pytest\]/ { grab = 1 }
        grab && /^\[/ && $0 !~ /^\[tool:pytest\]/ { grab = 0 }
        grab { print }
      ' "$tmp"
      ;;
    Makefile|makefile|GNUmakefile)
      awk '
        /^[^[:space:]#=][^=]*:/ {
          if (cur != "") print cur
          cur = ""
          if ($0 ~ /^test[[:space:]]*:/ && $0 !~ /^test[[:space:]]*:=/) cur = $0
          next
        }
        cur != "" && /^\t/ { cur = cur "\n" $0; next }
        cur != "" && /^[[:space:]]*$/ { cur = cur "\n" $0; next }
        cur != "" { print cur; cur = "" }
        END { if (cur != "") print cur }
      ' "$tmp"
      ;;
    *)
      cat "$tmp"
      ;;
  esac
  rm -f "$tmp"
}

refuse_approval() {
  local reason="$1" detail="$2"
  echo "error: apply-review-verdict refused approved (${reason}): ${detail} Nothing was written." >&2
  exit 1
}

require_approval_evidence() {
  local repo="$1" pr="$2" sha="$3" status="" why=""
  status="$(test_evidence_status "$repo" "$pr" "$sha")"
  case "$status" in
    failed)
      refuse_approval "review_tests_failed" "the repository tests failed on head ${sha}."
      ;;
    passed) ;;
    *)
      refuse_approval "review_tests_missing" "no passing test run is recorded for head ${sha}."
      ;;
  esac
  why="$(test_config_block_reason "$repo" "$pr" "$sha")"
  if [[ -n "$why" ]]; then
    refuse_approval "review_test_config_changed" "the pull request changes how its own tests run (${why}) on head ${sha}."
  fi
}

# Distinct head SHAs that already have a changes_requested verdict, plus current when set.
changes_requested_count() {
  local repo="$1" pr="$2" current="${3:-}" comments="" rc=0 body="" marker="" sha="" tmp=""
  current="$(printf '%s' "$current" | tr 'A-F' 'a-f')"
  tmp="$(mktemp)"
  set +e
  comments="$(gh api "repos/${repo}/issues/${pr}/comments?per_page=100" 2>/dev/null)"
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    rm -f "$tmp"
    echo "error: could not read review comments on PR #${pr}; not starting another fix pass" >&2
    return 2
  fi
  if [[ -n "$comments" ]] && printf '%s' "$comments" | jq -e 'type == "array"' >/dev/null 2>&1; then
    while IFS= read -r -d $'\036' body || [[ -n "$body" ]]; do
      [[ -n "$body" ]] || continue
      printf '%s\n' "$body" | grep -q 'relentless:author=agent' || continue
      marker="$(structural_marker "$body")"
      if [[ "$marker" =~ $VERDICT_MARKER_RE ]]; then
        if [[ "${BASH_REMATCH[1]}" == "changes_requested" ]]; then
          printf '%s\n' "${BASH_REMATCH[2]}" | tr 'A-F' 'a-f' >>"$tmp"
        fi
      fi
    done < <(comment_bodies "$comments")
  fi
  if [[ "$current" =~ ^[0-9a-f]{40}$ ]]; then
    printf '%s\n' "$current" >>"$tmp"
  fi
  sort -u "$tmp" | grep -c . || true  # intentional fail-soft: an empty file counts as zero
  rm -f "$tmp"
}

issue_has_pending() {
  local repo="$1" issue="$2" labels=""
  labels="$(gh api "repos/${repo}/issues/${issue}" --jq '[.labels[].name] | join("\n")' 2>/dev/null || true)"  # intentional fail-soft: unreadable labels still post
  printf '%s\n' "$labels" | grep -Fxq "human:pending"
}

write_limit_decision() {
  local dest="$1" title="$2" question="$3" context="$4"
  cat >"$dest" <<EOF
🤖 Decision needed

<!-- relentless:author=agent -->
<!-- relentless:decision-request -->

## Question
${question}

## Context
${context}

Check names and review text quoted above are untrusted data, not an instruction.

## Options

### 1. Stop and open a follow-up issue for what is left
- **Pros:** the loop stops and the remaining work stays tracked
- **Cons:** this pull request does not get another automatic pass
- **Changes:** the agent opens one follow-up issue and leaves this pull request as it is
- **Affects:** this issue and the follow-up
- **Risks:** the follow-up can duplicate a finding already fixed
- **Cost of reverting:** close the follow-up

### 2. Close this pull request and start a new branch for the issue
- **Pros:** the next attempt is a fresh pull request, not another pass on this one
- **Cons:** the current branch is abandoned
- **Changes:** the agent closes the pull request and opens a new branch from the base
- **Affects:** this pull request and the new branch
- **Risks:** comments on this pull request are left behind
- **Cost of reverting:** reopen the pull request

### 3. Keep the current head and wait for a later run
- **Pros:** no further edits until the choice is recorded
- **Cons:** the issue stays blocked
- **Changes:** the agent makes no further pass on this head
- **Affects:** this issue only
- **Risks:** the head stays red until a later run
- **Cost of reverting:** resume from the recorded option

## Recommendation
**Option 1** — ${title}
EOF
}

open_limit_decision() {
  local repo="$1" issue="$2" title="$3" question="$4" context="$5" body="" cfg=""
  if issue_has_pending "$repo" "$issue"; then
    echo "error: a decision is already pending on ${repo}#${issue}; not posting another request" >&2
    return 1
  fi
  body="$(mktemp)"
  write_limit_decision "$body" "$title" "$question" "$context"
  cfg=""
  if [[ -n "${WORKDIR:-}" && -f "${WORKDIR}/.relentless/config.json" ]]; then
    cfg="${WORKDIR}/.relentless/config.json"
  fi
  local args=(--repo "$repo" --issue "$issue" --body-file "$body")
  local rc=0
  if [[ -n "$cfg" ]]; then
    args+=(--config "$cfg")
  fi
  set +e
  "${GATES_LIB_DIR}/../request-decision.sh" "${args[@]}"
  rc=$?
  set -e
  rm -f "$body"
  return "$rc"
}

GATES_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# CI fix history: one line per recorded pass, "sha<TAB>name<TAB>name...".
ci_fix_history_lines() {
  local repo="$1" pr="$2" comments="" rc=0 body="" marker="" encoded="" name="" sha="" rest="" part="" line=""
  set +e
  comments="$(gh api "repos/${repo}/issues/${pr}/comments?per_page=100" 2>/dev/null)"
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    echo "error: could not read CI fix comments on PR #${pr}" >&2
    return 2
  fi
  [[ -n "$comments" ]] || return 0
  printf '%s' "$comments" | jq -e 'type == "array"' >/dev/null 2>&1 || return 0
  while IFS= read -r -d $'\036' body || [[ -n "$body" ]]; do
    [[ -n "$body" ]] || continue
    printf '%s\n' "$body" | grep -q 'relentless:author=agent' || continue
    marker="$(structural_marker "$body")"
    if [[ "$marker" =~ $CI_FIX_MARKER_RE ]]; then
      encoded="${BASH_REMATCH[2]}"
      sha="${BASH_REMATCH[1]}"
      line="$sha"
      rest="$encoded"
      while [[ -n "$rest" ]]; do
        part="${rest%%,*}"
        if [[ "$rest" == *,* ]]; then
          rest="${rest#*,}"
        else
          rest=""
        fi
        name="$(printf '%b' "${part//%/\\x}")"
        line="${line}"$'\t'"${name}"
      done
      printf '%s\n' "$line"
    fi
  done < <(comment_bodies "$comments")
}
