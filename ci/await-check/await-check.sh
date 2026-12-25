#!/usr/bin/env bash
# Wait until the check CHECK passes on the commit SHA. See action.yml.
set -euo pipefail

ACTIONS_APP_ID=15368 # GitHub Actions, the only app whose checks count
POLL_SECONDS=${POLL_SECONDS:-15}
RED_POLLS=${RED_POLLS:-20} # polls a finished red run gets for ci/rerun to start it again

if [[ ! "$SHA" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::error::sha must be a full commit SHA" >&2
  exit 2
fi
if [[ ! "$TIMEOUT_MINUTES" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::timeout-minutes must be a whole number" >&2
  exit 2
fi

# Prints one word: missing, pending, success or red.
state() {
  local latest status conclusion run
  latest="$(gh api --method GET "repos/$GH_REPO/commits/$SHA/check-runs" \
    -f check_name="$CHECK" -F app_id="$ACTIONS_APP_ID" -f filter=latest \
    --jq '.check_runs | max_by(.id) // {} | [.status // "missing", .conclusion // "none", .details_url // "none"] | @tsv')" || {
    echo pending # a failed lookup says nothing about the check
    return
  }
  IFS=$'\t' read -r status conclusion run <<<"$latest"
  if [ "$status" = missing ]; then
    echo missing
  elif [ "$status" != completed ]; then
    echo pending
  elif [ "$conclusion" = success ]; then
    echo success
  else
    run="${run#*/actions/runs/}"
    # A rerun keeps the old red check until its own gate job starts.
    if [ "$(gh api "repos/$GH_REPO/actions/runs/${run%%/*}" --jq .status || true)" = completed ]; then
      echo red
    else
      echo pending
    fi
  fi
}

deadline=$((SECONDS + TIMEOUT_MINUTES * 60))
red=0
last=""
while :; do
  now="$(state)"
  [ "$now" = "$last" ] || echo "$CHECK on $SHA: $now"
  last=$now
  case "$now" in
    success) exit 0 ;;
    red) red=$((red + 1)) ;;
    *) red=0 ;;
  esac
  if [ "$red" -ge "$RED_POLLS" ]; then
    echo "::error::$CHECK failed on $SHA. Fix the cause and merge it, or rerun CI and then this job." >&2
    exit 1
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "::error::$CHECK is $now on $SHA after $TIMEOUT_MINUTES minutes." >&2
    exit 1
  fi
  sleep "$POLL_SECONDS"
done
