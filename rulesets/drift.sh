#!/usr/bin/env bash
# Compare the live rulesets of every public repo of an organization with the files in this folder.
# Prints one line per difference and nothing when all is well. A repo may have more rules and more
# required checks than the files. Bypass actors are not compared: only a repo admin can read them.
# It also reads the workflow files of each repo and reports a pin of the shared repo that is not the
# major tag or a full SHA, a local copy of a shared workflow or action, and a pr-gate that needs a
# macOS or Windows job. Every repo must call fast-checks.yml (or keep a local betterleaks workflow),
# which runs betterleaks and zizmor, and a repo with a Cargo.toml must also call osv-scan.yml.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: drift.sh <owner>" >&2
  exit 2
fi
owner=$1
dir="$(cd "$(dirname "$0")" && pwd)"
shared_repo=workflows
major_tag=v1
sha_pattern='^[0-9a-f]{40}$'
workflow_dir=.github/workflows
fast_checks_file="fast-checks.yml"
osv_scan_file="osv-scan.yml"
local_leaks_file="betterleaks.yml"
# The gate name is the check that main.json requires.
pr_gate="$(jq -r '.rules[] | select(.type == "required_status_checks")
  | .parameters.required_status_checks[0].context' "$dir/main.json")"
[ -n "$pr_gate" ] || { echo "main.json requires no check" >&2; exit 1; }

# Print the body of a file in a repo. Prints nothing and succeeds when the file is not there.
# Any other error fails the run, so a broken token is not read as a clean repo.
read_path() {
  local reply
  if ! reply="$(gh api -H "Accept: application/vnd.github.raw" "repos/$owner/$1/contents/$2" 2>&1)"; then
    [[ "$reply" == *"HTTP 404"* ]] || { echo "cannot read $1/$2: $reply" >&2; exit 1; }
    return 0
  fi
  printf '%s\n' "$reply"
}

# Print the names in a folder of a repo that have the given type, file or dir.
list_path() {
  local reply
  if ! reply="$(gh api "repos/$owner/$1/contents/$2" --jq ".[] | select(.type == \"$3\") | .name" 2>&1)"; then
    [[ "$reply" == *"HTTP 404"* ]] || { echo "cannot list $1/$2: $reply" >&2; exit 1; }
    return 0
  fi
  [ -z "$reply" ] || printf '%s\n' "$reply"
}

# The reusable workflows and the actions that live in the shared repo.
shared_workflows=""
while read -r name; do
  [ -n "$name" ] || continue
  if read_path "$shared_repo" "$workflow_dir/$name" | grep -q 'workflow_call'; then
    shared_workflows+="$name"$'\n'
  fi
done < <(list_path "$shared_repo" "$workflow_dir" file)
shared_actions="$(list_path "$shared_repo" ci dir; list_path "$shared_repo" release dir)"

# Succeed when the body has a job that calls a reusable workflow of the given file name. The call
# may be shared (owner/repo/path@ref) or local (./path). A comment or a name is not a call.
calls_workflow() {
  local name=$1 body=$2
  grep -qE "^[[:space:]-]*uses:[[:space:]]*[\"']?[^[:space:]\"'#]*/${name//./\\.}([@\"'[:space:]]|$)" <<<"$body"
}

# Report what one workflow file of a repo gets wrong.
check_workflow() {
  local repo=$1 file=$2 body=$3 at ref name json
  at="$repo: $workflow_dir/$file"

  while read -r ref; do
    [ -n "$ref" ] || continue
    [ "$ref" = "$major_tag" ] || [[ "$ref" =~ $sha_pattern ]] ||
      echo "$at pins $owner/$shared_repo at $ref, want $major_tag or a full SHA"
  done < <(grep -oE "uses:[[:space:]]*[\"']?$owner/${shared_repo}[/@][^[:space:]\"']*" <<<"$body" |
    sed -n 's/.*@//p' || true)

  if [ "$repo" != "$shared_repo" ]; then
    while read -r name; do
      [ -n "$name" ] || continue
      if grep -qE "uses:[[:space:]]*[\"']?\./$workflow_dir/${name//./\\.}([[:space:]\"']|$)" <<<"$body"; then
        echo "$at uses a local copy of the shared workflow $name"
      fi
    done <<<"$shared_workflows"
    while read -r name; do
      [ -n "$name" ] || continue
      if grep -qE "uses:[[:space:]]*[\"']?\./(\.github/actions|ci|release)/${name//./\\.}([/[:space:]\"']|$)" <<<"$body"; then
        echo "$at uses a local copy of the shared action $name"
      fi
    done <<<"$shared_actions"
  fi

  # shellcheck disable=SC2016 # Ruby reads $stdin, the shell must not
  if ! json="$(ruby -ryaml -rjson -e 'puts JSON.generate(YAML.safe_load($stdin.read, aliases: true))' \
    <<<"$body" 2>/dev/null)"; then
    echo "$at is not valid YAML"
    return 0
  fi
  jq -r --arg at "$at" --arg gate "$pr_gate" '
    (.jobs // {}) as $jobs
    | ($jobs | to_entries[] | select(.key == $gate or (.value | type == "object" and .name == $gate))
        | .value.needs // [] | if type == "string" then [.] else . end | .[]) as $need
    | select(($jobs[$need] // {} | [.["runs-on"], .strategy.matrix?] | tojson) | test("macos|windows"; "i"))
    | "\($at) \($gate) needs the macOS or Windows job \($need)"' <<<"$json" | sort -u
}

repos="$(gh api --paginate "orgs/$owner/repos?type=public&per_page=100" \
  --jq '.[] | select((.archived or .fork) | not) | .name')"
[ -n "$repos" ] || { echo "no public repos found for $owner" >&2; exit 1; }

while read -r repo; do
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

  scans=false
  osv=false
  while read -r file; do
    [ -n "$file" ] || continue
    body="$(read_path "$repo" "$workflow_dir/$file")"
    check_workflow "$repo" "$file" "$body"
    if calls_workflow "$fast_checks_file" "$body" || calls_workflow "$local_leaks_file" "$body"; then
      scans=true
    fi
    if calls_workflow "$osv_scan_file" "$body"; then
      osv=true
    fi
  done < <(list_path "$repo" "$workflow_dir" file | grep -E '\.ya?ml$' || true)

  $scans || echo "$repo: no workflow calls $fast_checks_file, so betterleaks and zizmor do not run"
  if [ -n "$(read_path "$repo" Cargo.toml)" ] && ! $osv; then
    echo "$repo: has a Cargo.toml but no workflow calls $osv_scan_file"
  fi
done <<<"$repos"
