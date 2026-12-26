#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Igor Santos
# SPDX-License-Identifier: Apache-2.0
#
# select-runs.sh: prints the id of each workflow run that only served a pull
# request that is now closed.
#
# Usage: select-runs.sh --json-file FILE --repo OWNER/NAME --number N --closed-at TIME
#
# FILE holds one or more answers of `GET /repos/{repo}/actions/runs`. A run is
# printed when a pull request event started it from this repo before the
# closing, and it belongs to no other open pull request. GitHub lists only open
# pull requests on a run, so the closed one may be missing there. Exits 0, or 2
# on a usage error.
set -euo pipefail

EXIT_USAGE=2

die() {
  echo "select-runs: $*" >&2
  exit "$EXIT_USAGE"
}

json_file=''
repo=''
number=''
closed_at=''
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] || die "$1 needs a value"
  case "$1" in
    --json-file) json_file="$2" ;;
    --repo) repo="$2" ;;
    --number) number="$2" ;;
    --closed-at) closed_at="$2" ;;
    *) die "unknown argument: $1" ;;
  esac
  shift 2
done
[ -r "$json_file" ] || die "cannot read '$json_file'"
[ -n "$repo" ] || die "--repo is required"
[ -n "$closed_at" ] || die "--closed-at is required"
case "$number" in '' | *[!0-9]*) die "--number must be a number" ;; esac

jq -r -s --arg repo "$repo" --argjson number "$number" --arg closed "$closed_at" '
  [.[].workflow_runs[]
    | select(.event == "pull_request" or .event == "pull_request_target")
    | select(.head_repository.full_name == $repo)
    | select(.created_at < $closed)
    | select(all(.pull_requests[]?; .number == $number))
    | .id] | unique | .[]' "$json_file" || die "cannot parse $json_file"
