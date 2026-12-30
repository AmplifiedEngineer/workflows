#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

pass=0
# expect <label> <want: ok|fail> <allow skipped> <needs json>
expect() {
  local got=ok
  NEEDS="$4" ALLOW_SKIPPED="$3" bash ./gate.sh >/dev/null 2>&1 || got=fail
  [ "$got" = "$2" ] || { echo "FAIL $1: got $got, want $2" >&2; exit 1; }
  pass=$((pass + 1))
}

expect "all green" ok false '{"a":{"result":"success"},"b":{"result":"success"}}'
expect "one failed" fail true '{"a":{"result":"success"},"b":{"result":"failure"}}'
expect "one cancelled" fail true '{"a":{"result":"success"},"b":{"result":"cancelled"}}'
expect "skipped is refused" fail false '{"a":{"result":"success"},"b":{"result":"skipped"}}'
expect "skipped is allowed" ok true '{"a":{"result":"success"},"b":{"result":"skipped"}}'
expect "unknown result" fail true '{"a":{"result":""}}'
expect "no jobs" fail true '{}'
expect "bad input" fail true 'not json'
expect "empty input" fail true ''

# A gate that allows skipped jobs still fails on a failed candidate check or a failed OS job.
expect "non candidate with skipped OS jobs" ok true '{"candidate":{"result":"success"},"os":{"result":"skipped"}}'
expect "candidate with a failed OS job" fail true '{"candidate":{"result":"success"},"os":{"result":"failure"}}'
expect "failed candidate job" fail true '{"candidate":{"result":"failure"},"os":{"result":"skipped"}}'

echo "gate.test.sh: $pass checks passed"
