#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Igor Santos
# SPDX-License-Identifier: Apache-2.0
#
# select-runs.test.sh: offline tests for select-runs.sh.
#
# Usage: select-runs.test.sh
set -euo pipefail

cd "$(dirname "$0")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail() { echo "FAIL $*" >&2; exit 1; }

# run_json <id> <event> <created_at> <repo> <pull requests>
run_json() {
  printf '{"id":%s,"event":"%s","created_at":"%s","head_repository":{"full_name":"%s"},"pull_requests":%s}' "$@"
}

# expect <label> <wanted ids> <run json>...
expect() {
  local label="$1" want="$2" out
  shift 2
  local IFS=','
  printf '{"workflow_runs":[%s]}\n{"workflow_runs":[]}\n' "$*" >"$TMP/runs.json"
  out="$(bash ./select-runs.sh --json-file "$TMP/runs.json" --repo o/r --number 7 --closed-at 2026-01-01T10:00:00Z | tr '\n' ' ')"
  [ "$out" = "$want" ] || fail "$label: got '$out', want '$want'"
  pass=$((pass + 1))
}

before=2026-01-01T09:59:00Z
after=2026-01-01T10:00:00Z

expect "runs of the closed pull request" "1 2 " \
  "$(run_json 1 pull_request "$before" o/r '[]')" \
  "$(run_json 2 pull_request_target "$before" o/r '[{"number":7}]')"
expect "a push run is left alone" "" "$(run_json 1 push "$before" o/r '[]')"
expect "a run the closing started is left alone" "" "$(run_json 1 pull_request "$after" o/r '[]')"
expect "a run of another open pull request is left alone" "" \
  "$(run_json 1 pull_request "$before" o/r '[{"number":7},{"number":8}]')"
expect "a run from a fork is left alone" "" "$(run_json 1 pull_request "$before" x/r '[]')"
expect "a run listed twice is printed once" "1 " \
  "$(run_json 1 pull_request "$before" o/r '[]')" "$(run_json 1 pull_request "$before" o/r '[]')"

rc=0
bash ./select-runs.sh --json-file "$TMP/runs.json" --repo o/r --number x --closed-at "$after" 2>/dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "bad number: exit $rc, want 2"
pass=$((pass + 1))

echo "select-runs.test.sh: $pass checks passed"
