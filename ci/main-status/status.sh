#!/usr/bin/env bash
# Keep one open issue per workflow while it is red on the default branch.
set -euo pipefail

if [ "$RERAN" = true ]; then
  echo "The failed jobs run again. Nothing to report yet."
  exit 0
fi

run="$(gh api "repos/$GH_REPO/actions/runs/$RUN_ID")"
field() { jq -r "$1" <<<"$run"; }

if [ "$(field .event)" = pull_request ] || [ "$(field .head_branch)" != "$DEFAULT_BRANCH" ] ||
  [ "$(field .head_repository.full_name)" != "$GH_REPO" ]; then
  echo "Not a run on $DEFAULT_BRANCH."
  exit 0
fi
sha="$(field .head_sha)"
if [ "$(gh api "repos/$GH_REPO/git/ref/heads/$DEFAULT_BRANCH" --jq .object.sha)" != "$sha" ]; then
  echo "A newer commit is on $DEFAULT_BRANCH. Its own run reports the status."
  exit 0
fi

if [ "$(gh api "repos/$GH_REPO" --jq .has_issues)" != true ]; then
  echo "::notice::Issues are off in $GH_REPO, so nothing reports that $DEFAULT_BRANCH is red."
  exit 0
fi

name="$(field .name)"
url="$(field .html_url)"
title="$DEFAULT_BRANCH is red: $name"
issue="$(gh issue list --state open --author "github-actions[bot]" --limit 200 --json number,title |
  jq -r --arg title "$title" '[.[] | select(.title == $title) | .number][0] // empty')"

if [ "$(field .conclusion)" = success ]; then
  if [ -n "$issue" ]; then
    gh issue close "$issue" --comment "Green again: $url"
  else
    echo "$name is green."
  fi
  exit 0
fi

jobs="$(gh run view "$RUN_ID" --json jobs --jq '
  .jobs[] | select(.conclusion != "success" and .conclusion != "skipped") | "- [\(.name)](\(.url)): \(.conclusion)"')"
body="$(printf '%s\n\n%s\n\n%s\n' \
  "The \`$name\` workflow failed on $sha: $url" \
  "$jobs" \
  "No release can go out from this commit. Fix the cause and merge it. This issue closes when \`$name\` is green.")"
if [ -n "$issue" ]; then
  gh issue edit "$issue" --body "$body"
else
  gh issue create --title "$title" --body "$body"
fi
