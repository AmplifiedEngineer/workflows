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

echo "gate.test.sh: $pass checks passed"
