#!/usr/bin/env bash
# Offline tests: a stub gh answers from variables and records what would change.
set -euo pipefail
cd "$(dirname "$0")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "api repos/o/r/actions/runs/1") printf '%s' "$RUN" ;;
  "api repos/o/r/git/ref/heads/main") printf '%s\n' "$HEAD" ;;
  "api repos/o/r") echo "${HAS_ISSUES:-true}" ;;
  "issue list")
    # gh finds no issue for the name "app/github-actions", although it prints that name.
    [[ "$*" == *"--author github-actions[bot] "* ]] || { echo "wrong author: $*" >&2; exit 9; }
    printf '%s' "$ISSUES" ;;
  "run view") echo "- [test](url): failure" ;;
  "issue create" | "issue edit" | "issue close") echo "$2 $3" >> "$LOG" ;;
  *) echo "unexpected gh $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$TMP/gh"

pass=0
# run_json <event> <branch> <conclusion> [head repo]
run_json() {
  jq -n --arg e "$1" --arg b "$2" --arg c "$3" --arg r "${4:-o/r}" \
    '{event:$e,head_branch:$b,conclusion:$c,head_sha:"abc",name:"ci",html_url:"url",head_repository:{full_name:$r}}'
}
# expect <label> <want log> <reran> <head> <issues> <run>
expect() {
  : > "$TMP/log"
  LOG="$TMP/log" RERAN="$3" HEAD="$4" ISSUES="$5" RUN="$6" PATH="$TMP:$PATH" \
    GH_REPO=o/r RUN_ID=1 DEFAULT_BRANCH=main bash ./status.sh > "$TMP/out" 2>&1 ||
    { echo "FAIL $1: $(cat "$TMP/out")" >&2; exit 1; }
  got="$(cat "$TMP/log")"
  [ "$got" = "$2" ] || { echo "FAIL $1: got '$got', want '$2'" >&2; exit 1; }
  pass=$((pass + 1))
}

open='[{"number":7,"title":"main is red: ci"}]'
other='[{"number":8,"title":"main is red: docs"}]'
expect "red opens an issue" "create --title" false abc '[]' "$(run_json push main failure)"
expect "red again edits it" "edit 7" false abc "$open" "$(run_json push main failure)"
expect "green closes it" "close 7" false abc "$open" "$(run_json push main success)"
expect "green with no issue" "" false abc '[]' "$(run_json push main success)"
expect "another workflow's issue stays" "" false abc "$other" "$(run_json push main success)"
expect "nightly red counts" "create --title" false abc '[]' "$(run_json schedule main timed_out)"
expect "a rerun is not reported" "" true abc '[]' "$(run_json push main failure)"
expect "pull request is ignored" "" false abc '[]' "$(run_json pull_request main failure)"
expect "other branch is ignored" "" false abc '[]' "$(run_json push topic failure)"
expect "fork is ignored" "" false abc '[]' "$(run_json push main failure x/r)"
HAS_ISSUES=false expect "a repo without issues is skipped" "" false abc '[]' "$(run_json push main failure)"
expect "older commit is ignored" "" false def '[]' "$(run_json push main cancelled)"

echo "status.test.sh: $pass checks passed"
