#!/usr/bin/env bash
# Open a pull request with the changes in DIR and turn on auto-merge. See action.yml.
set -euo pipefail

NOT_FOUND="(HTTP 404)"

die() { echo "::error::$1" >&2; exit 1; }

if ! status="$(git -C "$DIR" status --porcelain --untracked-files=all)"; then
  die "Cannot read the git status of $DIR."
fi
if [ -z "$status" ]; then
  echo "::notice::Nothing changed in $DIR. No pull request for $REPO."
  exit 0
fi

echo "Looking for an open pull request from $BRANCH in $REPO."
# The owner prefix keeps a branch of the same name in a fork from matching.
open_pr="$(gh api -X GET "repos/$REPO/pulls" -f "head=${REPO%%/*}:$BRANCH" -f state=open \
  --jq '.[0].number // empty')" || die "Cannot list the pull requests of $REPO."
if [ -n "$open_pr" ]; then
  echo "::notice::Pull request #$open_pr for $BRANCH is still open in $REPO. Leaving it alone."
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "Looking for a leftover branch $BRANCH."
if gh api "repos/$REPO/git/ref/heads/$BRANCH" >/dev/null 2>"$work/lookup"; then
  echo "Deleting the leftover branch $BRANCH."
  gh api -X DELETE "repos/$REPO/git/refs/heads/$BRANCH" || die "Cannot delete the branch $BRANCH in $REPO."
elif ! grep -qF "$NOT_FOUND" "$work/lookup"; then
  cat "$work/lookup" >&2
  die "Cannot look up the branch $BRANCH in $REPO."
fi

echo "Collecting the changes in $DIR."
head="$(git -C "$DIR" rev-parse HEAD)" || die "Cannot read the HEAD commit of $DIR."
git -C "$DIR" add -A || die "Cannot stage the changes in $DIR."
# Without rename detection a rename is one deletion and one addition, which is what the mutation takes.
git -C "$DIR" diff --cached --name-status --no-renames -z HEAD > "$work/changes" \
  || die "Cannot list the changes in $DIR."
: > "$work/additions"
: > "$work/deletions"
while IFS= read -r -d '' kind && IFS= read -r -d '' path; do
  if [ "$kind" = D ]; then
    jq -n --arg path "$path" '{path: $path}' >> "$work/deletions"
  else
    base64 < "$DIR/$path" | tr -d '\n' | jq -Rs --arg path "$path" '{path: $path, contents: .}' >> "$work/additions"
  fi
done < "$work/changes"

jq -n --arg repo "$REPO" --arg branch "$BRANCH" --arg head "$head" --arg title "$TITLE" \
  --slurpfile additions "$work/additions" --slurpfile deletions "$work/deletions" \
  '{query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }",
    variables: {input: {
      branch: {repositoryNameWithOwner: $repo, branchName: $branch},
      message: {headline: $title},
      expectedHeadOid: $head,
      fileChanges: {additions: $additions, deletions: $deletions}
    }}}' > "$work/commit.json"

base="$(gh api "repos/$REPO" --jq .default_branch)" || die "Cannot read the default branch of $REPO."

echo "Creating the branch $BRANCH at $head."
gh api -X POST "repos/$REPO/git/refs" -f "ref=refs/heads/$BRANCH" -f "sha=$head" >/dev/null \
  || die "Cannot create the branch $BRANCH in $REPO."

echo "Committing to $BRANCH."
# GitHub signs commits made through createCommitOnBranch.
oid="$(gh api graphql --input "$work/commit.json" --jq '.data.createCommitOnBranch.commit.oid // empty')" \
  || die "Cannot commit to $BRANCH in $REPO."
[ -n "$oid" ] || die "GitHub did not create the commit on $BRANCH in $REPO."

echo "Opening the pull request against $base."
pr="$(gh api -X POST "repos/$REPO/pulls" -f "title=$TITLE" -f "head=$BRANCH" -f "base=$base" -f "body=$BODY" \
  --jq .number)" || die "Cannot open a pull request from $BRANCH in $REPO."

echo "Turning on auto-merge for pull request #$pr."
gh pr merge "$pr" --repo "$REPO" --auto --squash || die "Cannot turn on auto-merge for pull request #$pr in $REPO."
echo "Opened pull request #$pr in $REPO with auto-merge on."
