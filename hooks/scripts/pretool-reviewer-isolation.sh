#!/usr/bin/env bash
# PreToolUse: block an implementer from applying review:approved / apply-review-verdict / merge-if-ready.
# The signal that reaches this process is an untracked .relentless/worktree.json at the git toplevel
# of this process cwd, the payload cwd, or a directory the command names with `cd <dir>` or
# RELENTLESS_WORKTREE=<dir> (anywhere in the command, any assignment form).
# RELENTLESS_ROLE=implementer assigned anywhere in the command is an implementer signal even with no marker.
# Role env vars are an extra signal. Reviewer, qa, planner, and documenter stay on their own path.
# An inherited orchestrator role does not override a marker or a command that sets implementer.
# Codex native subagent payloads set agent_type (the main thread omits it). That value is the
# role even when cwd is the primary checkout. A separate `codex exec` implementer has no
# agent_type and still relies on RELENTLESS_ROLE. Claude payloads omit agent_type.
# Claude/Codex: exit 2 = block.
#
# Avoid false positives on docs/heredocs that merely *mention* approval or merge:
# strip heredoc bodies before matching, and require command-like patterns.
set -euo pipefail
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../core/scripts/lib/common.sh
source "${HOOK_DIR}/../../core/scripts/lib/common.sh"

INPUT="$(cat || true)"  # intentional: empty stdin ok
CMD="$(printf '%s' "$INPUT" | jq -r '.tool_input.command // .command // empty' 2>/dev/null || true)"  # intentional fail-soft
[[ -n "$CMD" ]] || exit 0

# Strip heredoc bodies so prose inside cat >file <<'EOF' … EOF does not match.
strip_heredocs() {
  awk '
    BEGIN { in_h=0; tag="" }
    {
      if (in_h) {
        close_re = "^[[:space:]]*" tag "[[:space:]]*$"
        if ($0 ~ close_re) { in_h=0; tag=""; next }
        next
      }
      if ($0 ~ /<<[-]?[[:space:]]*['\''"]?[A-Za-z_][A-Za-z0-9_]*['\''"]?/) {
        line = $0
        sub(/^.*<<[-]?[[:space:]]*/, "", line)
        gsub(/['\''"]/, "", line)
        split(line, a, /[^A-Za-z0-9_]/)
        tag = a[1]
        if (tag != "") {
          in_h = 1
          keep = $0
          sub(/<<.*/, "", keep)
          if (keep ~ /[^[:space:]]/) print keep
          next
        }
      }
      print
    }
  '
}

CMD_SCAN="$(printf '%s\n' "$CMD" | strip_heredocs)"

# Drop quoted regions so a message that only mentions gh api is not an invocation.
strip_quoted_regions() {
  local s="$1"
  local i=0 len=${#s} quote="" out="" c
  while [[ $i -lt $len ]]; do
    c="${s:i:1}"
    if [[ -n "$quote" ]]; then
      if [[ "$c" == "$quote" ]]; then quote=""; fi
      i=$((i + 1))
      continue
    fi
    if [[ "$c" == "'" || "$c" == '"' ]]; then
      quote="$c"
      i=$((i + 1))
      continue
    fi
    out+="$c"
    i=$((i + 1))
  done
  printf '%s' "$out"
}

# 0 when this gh api argv has more than one method flag or any --input.
# -X / --method count once each, including -XPOST and --method=POST.
# One explicit GET plus -f/-F is not denied here.
gh_api_args_denied() {
  local method=0 token next
  while [[ $# -gt 0 ]]; do
    token="$1"
    shift
    [[ "$token" == "--" ]] && break
    if [[ "$token" == "--input" || "$token" == --input=* ]]; then
      return 0
    fi
    if [[ "$token" == "-X" || "$token" == "--method" ]]; then
      method=$((method + 1))
      if [[ $# -gt 0 ]]; then
        next="$1"
        if [[ "$next" != -* ]]; then
          shift
        fi
      fi
      continue
    fi
    if [[ "$token" == -X?* || "$token" == --method=* ]]; then
      method=$((method + 1))
      continue
    fi
  done
  [[ "$method" -gt 1 ]]
}

# 0 when any gh api invocation in the command is denied.
reviewer_gh_api_unsafe() {
  local scan line base i j n
  local -a words args
  scan="$(strip_quoted_regions "$CMD_SCAN")"
  scan="${scan//||/$'\n'}"
  scan="${scan//&&/$'\n'}"
  scan="${scan//;/$'\n'}"
  scan="${scan//|/$'\n'}"
  scan="${scan//&/$'\n'}"
  while IFS= read -r line || [[ -n "$line" ]]; do
    words=()
    read -r -a words <<< "$line" || true  # intentional: empty segment
    n=${#words[@]}
    i=0
    while [[ $i -lt $n ]]; do
      base="${words[$i]##*/}"
      if [[ "$base" == "gh" && $((i + 1)) -lt $n && "${words[$((i + 1))]}" == "api" ]]; then
        args=()
        j=$((i + 2))
        while [[ $j -lt $n ]]; do
          args+=("${words[$j]}")
          j=$((j + 1))
        done
        if [[ ${#args[@]} -gt 0 ]] && gh_api_args_denied "${args[@]}"; then
          return 0
        fi
      fi
      i=$((i + 1))
    done
  done <<< "$scan"
  return 1
}

ROLE="${RELENTLESS_ROLE:-${CODEX_THREAD_ROLE:-}}"
# Payload agent_type wins over CLAUDE_AGENT and AGENT_NAME. jq failure leaves it empty.
PAYLOAD_AGENT="$(printf '%s' "$INPUT" | jq -r '.agent_type // empty' 2>/dev/null || true)"  # intentional fail-soft
AGENT="${PAYLOAD_AGENT:-${CLAUDE_AGENT:-${AGENT_NAME:-}}}"

# worktree-create writes this marker. Claude does not export a role into the
# hook process; the worktree brief puts `export RELENTLESS_ROLE=implementer`
# on the command itself. A Codex child can inherit RELENTLESS_ROLE=orchestrator
# from the parent. An untracked marker is still the implementer signal in both
# cases. A tracked marker is on every checkout of that commit, including main, so it
# is not a role signal. protect-worktree-write still treats a present file as
# a worktree for path confinement; that check is not this role check.
worktree_marker_at() {
  local dir="$1" top=""
  [[ -n "$dir" && -d "$dir" ]] || return 1
  if git -C "$dir" rev-parse --show-toplevel >/dev/null 2>&1; then
    top="$(git -C "$dir" rev-parse --show-toplevel)"
  else
    return 1
  fi
  [[ -f "$top/.relentless/worktree.json" ]] || return 1
  if git -C "$top" ls-files --error-unmatch .relentless/worktree.json >/dev/null 2>&1; then
    return 1
  fi
  return 0
}

# Command-string signals. A linear grep scan, not a shell parser: it must stay
# fast on any payload (a hook that times out fails open) and it errs toward
# blocking. Two signals, read anywhere in the command (heredoc bodies dropped):
# - a RELENTLESS_ROLE=implementer assignment (export, inline, or env), and
# - a worktree directory named by `cd <dir>` or RELENTLESS_WORKTREE=<dir> that
#   has the untracked marker.
# Paths are not evaluated (no $VAR or ~ expansion); relative paths use the
# payload cwd. Out of scope: pushd, bash -c with a nested quoted script, and a
# script that calls gh internally.
# More distinct directories than this and the command is treated as naming a
# worktree (fail closed) instead of spending the hook timeout on git calls.
CMD_SIGNAL_MAX_DIRS=200

command_sets_implementer_role() {
  printf '%s\n' "$CMD_SCAN" | grep -E '(^|[^A-Za-z0-9_])RELENTLESS_ROLE=("implementer"|'"'"'implementer'"'"'|implementer)([^A-Za-z0-9_-]|$)' >/dev/null
}

# Prints candidate directories in command order, one per line, unquoted.
# Lines are tagged: "c <dir>" for a cd target, "w <dir>" for RELENTLESS_WORKTREE.
command_dir_candidates() {
  local re_val='("[^"]*"|'"'"'[^'"'"']*'"'"'|([^[:space:];&|()"'"'"'\\]|\\.)+)'
  local cd_opts='((-[LPe]+|--)[[:space:]]+)*'
  printf '%s\n' "$CMD_SCAN" \
    | grep -oE "((^|[[:space:];&|(])cd[[:space:]]+${cd_opts}${re_val})|((^|[^A-Za-z0-9_])RELENTLESS_WORKTREE=${re_val})" \
    | sed -E -e "s/^[[:space:];&|(]*cd[[:space:]]+${cd_opts}/c /" -e 's/^.*RELENTLESS_WORKTREE=/w /' \
    | sed -E -e 's/^(.) "(.*)"$/\1 \2/' -e "s/^(.) '(.*)'\$/\\1 \\2/" -e 's/\\(.)/\1/g' \
    || true  # intentional: no match is fine
}

command_names_marked_worktree() {
  local line="" kind="" dir="" base="" cur="" n=0
  if command -v jq >/dev/null 2>&1 && [[ -n "${INPUT:-}" ]]; then
    base="$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null || true)"  # intentional fail-soft
  fi
  [[ -n "$base" ]] || base="$(pwd)"
  cur="$base"
  while IFS= read -r line; do
    kind="${line%% *}"
    dir="${line#* }"
    [[ -n "$dir" && "$line" == *" "* ]] || continue
    n=$((n + 1))
    if [[ "$n" -gt "$CMD_SIGNAL_MAX_DIRS" ]]; then
      return 0
    fi
    case "$dir" in
      /*)
        worktree_marker_at "$dir" && return 0
        [[ "$kind" == c ]] && cur="$dir"
        ;;
      *)
        # A relative cd follows the cds before it; also try the payload cwd.
        worktree_marker_at "${cur%/}/${dir}" && return 0
        worktree_marker_at "${base%/}/${dir}" && return 0
        [[ "$kind" == c ]] && cur="${cur%/}/${dir}"
        ;;
    esac
  done < <(command_dir_candidates)
  return 1
}

in_implementer_worktree() {
  local pcwd=""
  if worktree_marker_at "$(pwd)"; then
    return 0
  fi
  if command -v jq >/dev/null 2>&1 && [[ -n "${INPUT:-}" ]]; then
    pcwd="$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null || true)"  # intentional fail-soft
  fi
  if [[ -n "$pcwd" ]] && worktree_marker_at "$pcwd"; then
    return 0
  fi
  command_names_marked_worktree
}

# Env role is an extra signal. Reviewer, qa, planner, and documenter are not
# implementers, even inside a worktree. Orchestrator is not that exception:
# a Codex child inherits RELENTLESS_ROLE=orchestrator, and the untracked marker
# (process cwd, payload cwd, or a marked directory the command names) still
# means implementer. RELENTLESS_ROLE=implementer written anywhere in the
# command is the same signal when this process has no other role, even if the
# assignment only applies to another simple command on the line: the hook
# blocks rather than guesses. Orchestrators merge with merge-if-ready.sh from
# the main checkout, which passes.
is_implementer=0
other_role=0
case "$ROLE" in
  reviewer|qa|planner|documenter) other_role=1 ;;
esac
case "$AGENT" in
  reviewer|qa|planner|documenter|*:reviewer|*:qa|*:planner|*:documenter) other_role=1 ;;
esac
if [[ "$ROLE" == "implementer" ]] || [[ "$AGENT" == *"implementer"* ]]; then
  is_implementer=1
elif [[ "$other_role" -eq 0 ]] && command_sets_implementer_role; then
  is_implementer=1
elif [[ "$other_role" -eq 0 ]] && in_implementer_worktree; then
  is_implementer=1
fi

# Label/verdict application (not merge-if-ready — orchestrator must run that)
looks_like_review_label() {
  echo "$CMD_SCAN" | grep -qE '(^|[[:space:];|&])(\./|[^[:space:]]*/)?apply-review-verdict\.sh([[:space:]]|$)' \
    || echo "$CMD_SCAN" | grep -qE 'gh[[:space:]]+(label[[:space:]]+(add|create|edit)|issue[[:space:]]+edit|pr[[:space:]]+edit)[^|;]*review:approved' \
    || echo "$CMD_SCAN" | grep -qE 'gh[[:space:]]+api[[:space:]][^|;]*review:approved'
}

looks_like_merge_if_ready() {
  echo "$CMD_SCAN" | grep -qE '(^|[[:space:];|&])(\./|[^[:space:]]*/)?merge-if-ready\.sh([[:space:]]|$)'
}

looks_like_push_or_pr_merge() {
  echo "$CMD_SCAN" | grep -qE '(^|[[:space:];|&])git[[:space:]]+push([[:space:]]|$)' \
    || echo "$CMD_SCAN" | grep -qE 'gh[[:space:]]+pr[[:space:]]+(create|merge)([[:space:]]|$)'
}

# Scan literal words of each simple command. Quoted arguments stay together
# and shell separators inside them cannot start a new command.
looks_like_gh_merge() {
  # Retain the original check for plain merges behind shell wrappers.
  if printf '%s\n' "$CMD_SCAN" | grep -E 'gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)' >/dev/null; then
    return 0
  fi
  printf '%s\n' "$CMD_SCAN" | LC_ALL=C awk '
    function is_merge(    i, word, method, endpoint, options) {
      i = 1
      while (i <= count && words[i] ~ /^((env|command|if|then|elif|else|while|until|do|!|[{])$|[A-Za-z_][A-Za-z0-9_]*=)/) i++
      if (words[i] !~ /(^|\/)gh$/) return 0
      i++
      while (i <= count) {
        word = words[i]
        if (word == "-R" || word == "--repo") i += 2
        else if (word ~ /^(-R.+|--repo=)/) i++
        else break
      }
      if (words[i] == "pr") return words[i+1] == "merge"
      if (words[i] != "api") return 0
      options = 1
      for (i++; i <= count; i++) {
        word = words[i]
        if (options && word == "--") options = 0
        else if (options && (word == "-X" || word == "--method")) method = words[++i]
        else if (options && word ~ /^-X./) method = substr(word, 3)
        else if (options && word ~ /^--method=/) method = substr(word, 10)
        else if (options && word ~ /^(-f|-F|-H|-q|-t|--cache|--field|--header|--hostname|--input|--jq|--preview|--raw-field|--template)$/) i++
        else if ((!options || word !~ /^-/) && endpoint == "") endpoint = word
      }
      return (toupper(method) == "PUT" && endpoint ~ /^\/?repos\/[^\/]+\/[^\/]+\/pulls\/[0-9]+\/merge(\?.*)?$/)
    }
    function end_word() {
      if (in_word) words[++count] = word_text
      in_word = 0
      word_text = ""
    }
    function end_command() {
      end_word()
      if (is_merge()) found = 1
      while (count) delete words[count--]
    }
    function append_span(end) {
      if (end > span_start) word_text = word_text substr($0, span_start, end - span_start)
    }
    # Keep reading after a match so the upstream printf cannot hit SIGPIPE.
    !found {
      continued = 0
      span_start = 1
      line_length = length($0)
      for (pos = 1; pos <= line_length && !found; pos++) {
        char = substr($0, pos, 1)
        if (char == "\\" && quote != single) {
          append_span(pos)
          if (pos == line_length) { continued = 1; break }
          in_word = 1
          word_text = word_text substr($0, ++pos, 1)
          span_start = pos + 1
        } else if (quote != "") {
          if (char == quote) {
            append_span(pos)
            span_start = pos + 1
            quote = ""
          }
        } else if (char == single || char == "\"") {
          append_span(pos)
          span_start = pos + 1
          in_word = 1
          quote = char
        } else if (char == "#" && !in_word) {
          break
        } else if (char ~ /[;&|()[:space:]]/) {
          append_span(pos)
          span_start = pos + 1
          if (char ~ /[;&|()]/) end_command()
          else end_word()
        } else {
          in_word = 1
        }
      }
      if (!continued && !found) {
        append_span(pos)
        if (quote == "") end_command()
        else word_text = word_text "\n"
      }
    }
    BEGIN { single = sprintf("%c", 39) }
    END { exit !found }
  '
}

if [[ "$is_implementer" -eq 1 ]]; then
  if looks_like_review_label || looks_like_merge_if_ready || looks_like_gh_merge; then
    echo "[relentless] BLOCKED: implementer role must stop at state:review. Do not apply review labels or merge. Orchestrator spawns isolated reviewer." >&2
    exit 2
  fi
  exit 0
fi

# Reviewer-side checks follow layers.review. The implementer block above does not.
# Missing config keeps the checks (they were always on before layers).
# No layers object keeps them on (1.4.11). A config that does not parse fails
# closed: PreToolUse treats exit 1 as a non-blocking error, so this hook
# exits 2 and names the file. Scripts still exit 1.
review_layer_active() {
  local top cfg err
  top="$(git rev-parse --show-toplevel 2>/dev/null || true)"  # intentional fail-soft: not every cwd is a checkout
  cfg=""
  if [[ -n "$top" && -f "${top}/.relentless/config.json" ]]; then
    cfg="${top}/.relentless/config.json"
  elif [[ -f .relentless/config.json ]]; then
    cfg="$(pwd)/.relentless/config.json"
  else
    return 0
  fi
  if ! err="$(jq empty "$cfg" 2>&1)"; then
    echo "error: ${cfg} failed to parse: ${err}" >&2
    exit 2
  fi
  layer_enabled review "$cfg"
}

# Reviewer only. The gh allowlist star matches the rest of the command, so a
# second method flag or --input still looks like an allowed GET. Deny those here.
# One -X/--method, including with -f/-F, stays allowed. Other roles are unchanged.
is_reviewer=0
if [[ "$ROLE" == "reviewer" || "$AGENT" == "reviewer" || "$AGENT" == *":reviewer" ]]; then
  is_reviewer=1
fi
if [[ "$is_reviewer" -eq 1 ]] && review_layer_active && reviewer_gh_api_unsafe; then
  echo "[relentless] BLOCKED: reviewer gh api may use one -X/--method and must not pass --input." >&2
  exit 2
fi

# Non-implementer heuristic: applying review:approved AND pushing/merging in one bash
# (self-review in same session). Orchestrator-only merge-if-ready is allowed.
if looks_like_review_label && looks_like_push_or_pr_merge; then
  echo "[relentless] BLOCKED: do not self-review and push/merge in the same session. Stop at state:review; orchestrator spawns isolated reviewer then merge-if-ready." >&2
  exit 2
fi

exit 0
