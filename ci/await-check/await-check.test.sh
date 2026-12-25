#!/usr/bin/env bash
# Offline tests: a stub gh gives one check state per poll, and the last one repeats.
set -euo pipefail
cd "$(dirname "$0")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *check-runs*)
    n=$(cat "$COUNT"); echo $((n + 1)) > "$COUNT"
    line=$(sed -n "$((n + 1))p" "$STATES"); [ -n "$line" ] || line=$(tail -n1 "$STATES")
    [ "$line" != error ] || exit 1
    echo "$line" | tr ' ' '\t' ;;
  *actions/runs/5*) echo in_progress ;;
  *actions/runs/6*) echo completed ;;
  *) echo "unexpected gh $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$TMP/gh"

pass=0
sha=0123456789012345678901234567890123456789
# expect <label> <want exit> <states, one per poll>...
expect() {
  local label=$1 want=$2 code=0
  shift 2
  printf '%s\n' "$@" > "$TMP/states"
  echo 0 > "$TMP/count"
  STATES="$TMP/states" COUNT="$TMP/count" PATH="$TMP:$PATH" POLL_SECONDS=0 RED_POLLS=3 GH_REPO=o/r \
    CHECK=release-gate SHA="${TEST_SHA:-$sha}" TIMEOUT_MINUTES="${TEST_TIMEOUT:-1}" \
    bash ./await-check.sh > "$TMP/out" 2>&1 || code=$?
  [ "$code" = "$want" ] || { echo "FAIL $label: exit $code, want $want: $(cat "$TMP/out")" >&2; exit 1; }
  pass=$((pass + 1))
}

ok="completed success https://x/actions/runs/6/job/1"
over="completed failure https://x/actions/runs/6/job/1"
rerunning="completed failure https://x/actions/runs/5/job/1"
expect "green at once" 0 "$ok"
expect "waits for a check that does not exist yet" 0 "missing none none" "queued none none" "$ok"
expect "red and the run is over" 1 "$over"
expect "a rerun that passes" 0 "$over" "$over" "$rerunning" "$rerunning" "$rerunning" "$rerunning" "$ok"
expect "a failed lookup is not red" 0 error error error error "$ok"
expect "skipped is not green" 1 "completed skipped https://x/actions/runs/6/job/1"
TEST_SHA=main expect "a branch name is refused" 2 "$ok"
TEST_TIMEOUT=soon expect "a bad timeout is refused" 2 "$ok"

echo "await-check.test.sh: $pass checks passed"
