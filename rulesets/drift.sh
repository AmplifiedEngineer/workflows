#!/usr/bin/env bash
# Compare the live rulesets of every public repo of an organization with the files in this folder.
# Prints one line per difference and nothing when all is well. A repo may have more rules and more
# required checks than the files. Repos in EXEMPT_REPOS are skipped. Bypass actors are not compared:
# only a repo admin can read them.
set -euo pipefail

# These repos do not follow the CI standard. The list is separated by spaces.
EXEMPT_REPOS=".github"

if [ "$#" -ne 1 ]; then
  echo "usage: drift.sh <owner>" >&2
  exit 2
fi
owner=$1
dir="$(cd "$(dirname "$0")" && pwd)"

repos="$(gh api --paginate "orgs/$owner/repos?type=public&per_page=100" \
  --jq '.[] | select((.archived or .fork) | not) | .name')"
[ -n "$repos" ] || { echo "no public repos found for $owner" >&2; exit 1; }

while read -r repo; do
  [[ " $EXEMPT_REPOS " != *" $repo "* ]] || continue
  live="$(gh api --paginate "repos/$owner/$repo/rulesets?per_page=100" --jq '.[] | [.id, .name] | @tsv')"
  for file in main release; do
    wanted="$dir/$file.json"
    name="$(jq -r .name "$wanted")"
    id="$(awk -F'\t' -v name="$name" '$2 == name { print $1; exit }' <<<"$live")"
    if [ -z "$id" ]; then
      echo "$repo: the ruleset \"$name\" is missing"
      continue
    fi
    gh api "repos/$owner/$repo/rulesets/$id" | jq -r --arg repo "$repo" --slurpfile wanted "$wanted" '
      def rule($set; $type): [$set.rules[] | select(.type == $type)][0];
      def checks($set): [rule($set; "required_status_checks").parameters.required_status_checks[]?
        | {context, integration_id}];
      . as $live | $wanted[0] as $want | "\($repo): the ruleset \"\($want.name)\"" as $at
      | (if $live.enforcement != $want.enforcement then "\($at) is \($live.enforcement)" else empty end),
        (if $live.conditions.ref_name != $want.conditions.ref_name then "\($at) covers other refs" else empty end),
        ($want.rules[].type | select(rule($live; .) == null) | "\($at) lost the rule \(.)"),
        ((checks($want) - checks($live))[] | "\($at) no longer requires \(.context)"),
        (rule($want; "pull_request").parameters as $pr
          | select($pr != null and rule($live; "pull_request") != null)
          | $pr | to_entries[] | select(rule($live; "pull_request").parameters[.key] != .value)
          | "\($at) has another value for \(.key)")'
  done
done <<<"$repos"
