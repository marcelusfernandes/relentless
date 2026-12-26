#!/usr/bin/env bash
# Exercise review bundle filtering with a real Git patch and a stubbed GitHub CLI.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
REPO="$TMP/consumer repo"
OUT="$TMP/review-bundle.md"
mkdir -p "$TMP/bin" "$TMP/outside" "$REPO/subdir"

cat >"$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  'issue view') printf '# Issue title\n\nAcceptance criteria\n' ;;
  'pr view')
    [[ "$*" == *'--json body,title,baseRefOid'* ]] || exit 1
    printf '%s\n# PR: Test PR\n\nQA evidence\n' "$PR_BASE" ;;
  'pr diff')
    cat "$PR_DIFF"
    if [[ "${FAIL_DIFF:-0}" == 1 ]]; then
      echo 'API returned a partial diff' >&2
      exit 17
    fi ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"
export PR_DIFF="$TMP/pr.diff"

fixture_git() { git -C "$REPO" "$@"; }
fixture_git init -q
fixture_git config user.email bundle@example.com
fixture_git config user.name 'Bundle Test'
fixture_git config core.quotePath true
mkdir -p "$REPO/generated" "$REPO/nested"
cat >"$REPO/.gitattributes" <<'ATTRS'
generated/** linguist-generated
*.automatic linguist-generated=true
*.manual linguist-generated=false
ATTRS
printf '*.auto linguist-generated=true\n' >"$REPO/nested/.gitattributes"
printf 'old line\n' >"$REPO/generated/large file.js"
printf 'before\n' >"$REPO/nested/nested.auto"
printf 'before\n' >"$REPO/generated/with"$'\t'"tab.js"
printf 'generated renamed source\n' >"$REPO/generated/from old.js"
printf 'manual renamed source\n' >"$REPO/old manual.js"
printf 'manual renamed into generated\n' >"$REPO/from manual.js"
printf 'generated renamed into manual\n' >"$REPO/generated/from automatic.js"
printf 'review this change\n' >"$REPO/plain.manual"
printf 'old source\n' >"$REPO/kept-by-base.js"
printf 'manual lockfile example\n' >"$REPO/yarn.lock.example"
printf 'manual lockfile rename\n' >"$REPO/moved file.js"
printf 'lockfile payload\n' >"$REPO/nested/yarn.lock"
fixture_git add .
fixture_git commit -qm 'Base'
export PR_BASE
PR_BASE="$(fixture_git rev-parse HEAD)"

# GitHub emits the text patch, even if the resulting tree flags the file generated.
printf 'kept-by-base.js linguist-generated\n' >>"$REPO/.gitattributes"
printf 'generated/** -linguist-generated\n' >>"$REPO/.gitattributes"
awk 'BEGIN { for (i = 0; i < 30188; i++) print "large generated payload intentionally excluded" }' \
  >"$REPO/generated/large file.js"
printf 'before\nafter nested\n' >"$REPO/nested/nested.auto"
printf 'before\nafter tab\n' >"$REPO/generated/with"$'\t'"tab.js"
printf 'new automatic\n' >"$REPO/new.automatic"
printf 'manual change\n' >>"$REPO/plain.manual"
printf 'manual change\n' >>"$REPO/kept-by-base.js"
printf 'manual change\n' >>"$REPO/yarn.lock.example"
printf 'changed lockfile payload\n' >>"$REPO/nested/yarn.lock"
fixture_git mv 'generated/from old.js' 'generated/to new.js'
fixture_git mv 'old manual.js' 'new manual.js'
fixture_git mv 'from manual.js' 'generated/to manual.js'
fixture_git mv 'generated/from automatic.js' 'to automatic.js'
fixture_git mv 'moved file.js' 'Cargo.lock'
fixture_git add .
fixture_git commit -qm 'PR head'
fixture_git -c diff.renames=true diff --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ "$PR_BASE" HEAD >"$PR_DIFF"

bundle() {
  "$BASH" "$ROOT/core/scripts/build-review-bundle.sh" --repo demo/consumer --pr 10 --issue 11 \
    --workdir "$1" --out "$OUT"
}

has() {
  grep -Fq -- "$1" "$OUT" || { echo "Bundle missing: $1" >&2; exit 1; }
}

lacks() {
  if grep -Fq -- "$1" "$OUT"; then
    echo "Bundle unexpectedly contains: $1" >&2
    exit 1
  fi
}

bundle "$REPO/subdir"
has 'Acceptance criteria'
has 'QA evidence'
has 'diff --git a/.gitattributes b/.gitattributes'
has 'diff --git a/plain.manual b/plain.manual'
has 'diff --git a/kept-by-base.js b/kept-by-base.js'
has 'diff --git a/yarn.lock.example b/yarn.lock.example'
has 'rename to new manual.js'
has 'rename from from manual.js'
has 'rename to to automatic.js'
has 'rename to Cargo.lock'
has 'skipped (generated): generated/large file.js, +30188 lines, -1 lines'
has 'skipped (generated): nested/nested.auto, +1 lines, -0 lines'
has 'skipped (generated): new.automatic, +1 lines, -0 lines'
has "skipped (generated): 'generated/with"'\ttab.js'"', +1 lines, -0 lines"
has 'skipped (generated): generated/from old.js -> generated/to new.js, +0 lines, -0 lines'
lacks 'diff --git a/nested/yarn.lock'
lacks 'large generated payload intentionally excluded'
lacks 'rename to generated/to new.js'

bundle "$TMP/outside" 2>"$TMP/stderr"
grep -Fq 'no Git checkout for generated file attributes' "$TMP/stderr"
has 'large generated payload intentionally excluded'
lacks 'diff --git a/nested/yarn.lock'

PR_BASE=0123456789012345678901234567890123456789 bundle "$REPO" 2>"$TMP/stderr"
grep -Fq 'could not read generated file attributes from PR base' "$TMP/stderr"
has 'large generated payload intentionally excluded'

printf 'previous bundle\n' >"$OUT"
status=0
FAIL_DIFF=1 bundle "$REPO" 2>"$TMP/stderr" || status=$?
[[ "$status" == 17 ]]
grep -Fq 'API returned a partial diff' "$TMP/stderr"
[[ "$(cat "$OUT")" == 'previous bundle' ]]

echo 'Review bundle tests passed'
