#!/usr/bin/env bash
# Pass only when every job in NEEDS (the toJSON(needs) of a caller job) succeeded.
# With ALLOW_SKIPPED=true a skipped job passes too.
set -euo pipefail

count="$(jq -er 'if type == "object" then length else error("not an object") end' <<<"$NEEDS")"
if [ "$count" -eq 0 ]; then
  echo "::error::The gate lists no jobs, so it checks nothing. Add needs to the job."
  exit 1
fi
jq -r 'to_entries[] | "\(.value.result)\t\(.key)"' <<<"$NEEDS"
bad="$(jq -r --arg skipped "${ALLOW_SKIPPED:-false}" '
  [to_entries[]
   | select(.value.result != "success" and ((.value.result == "skipped" and $skipped == "true") | not))
   | "\(.key) (\(.value.result))"] | join(", ")' <<<"$NEEDS")"
if [ -n "$bad" ]; then
  echo "::error::Not green: $bad"
  exit 1
fi
