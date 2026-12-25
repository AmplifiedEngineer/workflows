#!/usr/bin/env bash
# Create or update a repo ruleset from a JSON file in this folder. Safe to run again.
# On update it keeps the repo's own bypass actors, unless the file sets bypass_actors.
# Needs a token with repo admin.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: apply.sh <owner/repo> <ruleset.json>" >&2
  exit 2
fi
repo=$1
file=$2
name=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' "$file")

id=$(gh api "repos/$repo/rulesets" --jq "map(select(.name == \"$name\")) | .[0].id // empty")
if [ -z "$id" ]; then
  gh api -X POST "repos/$repo/rulesets" --input "$file" --jq '"created ruleset \(.id)"'
  exit 0
fi

body=$(mktemp)
trap 'rm -f "$body"' EXIT
gh api "repos/$repo/rulesets/$id" | python3 -c '
import json, sys
current = json.load(sys.stdin)
wanted = json.load(open(sys.argv[1]))
wanted.setdefault("bypass_actors", current.get("bypass_actors", []))
json.dump(wanted, sys.stdout)' "$file" > "$body"
gh api -X PUT "repos/$repo/rulesets/$id" --input "$body" --jq '"updated ruleset \(.id)"'
