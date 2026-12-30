#!/usr/bin/env bash
# Point the major alias tag v1 at the commit of the release tag TAG.
# v1 only moves to a higher version, unless ALLOW_BACK=true (a rollback).
set -euo pipefail

version='(0|[1-9][0-9]*)'

fail() {
  echo "::error::$*" >&2
  exit 1
}

finish() {
  echo "moved=$1" >> "$GITHUB_OUTPUT"
  echo "$2"
  exit 0
}

# Print the "sha type" of a listed ref, or nothing when the ref is not there.
ref_object() {
  jq -r --arg ref "refs/tags/$1" '.[] | select(.ref == $ref) | "\(.object.sha) \(.object.type)"' <<<"$refs"
}

# Print the commit behind a ref. An annotated tag is a tag object that can point at another one.
peel() {
  local sha type reply
  read -r sha type <<<"$1"
  while [ "$type" = tag ]; do
    reply="$(gh api "repos/$GITHUB_REPOSITORY/git/tags/$sha")" || fail "Cannot read tag object $sha."
    reply="$(jq -er '"\(.object.sha) \(.object.type)"' <<<"$reply")" || fail "Bad reply for tag object $sha."
    read -r sha type <<<"$reply"
  done
  [ "$type" = commit ] || fail "Object $sha is a $type, not a commit."
  echo "$sha"
}

[[ "$TAG" =~ ^v$version\.$version\.$version$ ]] || fail "TAG '$TAG' is not of the form vX.Y.Z."
[[ "$ALLOW_BACK" =~ ^(true|false)$ ]] || fail "ALLOW_BACK is '$ALLOW_BACK', want true or false."
[[ "$TAG" == v1.* ]] || finish false "$TAG is not a v1 release, so v1 stays."

# One listing holds v1 and every v1.x.y tag. A failed or unreadable reply must stop here,
# because a missing v1 in it means v1 gets created.
refs="$(gh api --paginate "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/v1")" || fail "Cannot list the v1 tags."
refs="$(jq -ces 'if length > 0 and all(type == "array") then add else error("not a list") end' <<<"$refs")" ||
  fail "The list of v1 tags is not readable."

object="$(ref_object "$TAG")"
[ -n "$object" ] || fail "Tag $TAG does not exist."
target="$(peel "$object")"
# A run that only recreates a missing release must not move v1 back onto a rolled back tag.
if [ -n "${COMMIT:-}" ] && [ "$COMMIT" != "$target" ]; then
  finish false "$TAG was not released from this commit, so v1 stays."
fi

object="$(ref_object v1)"
if [ -z "$object" ]; then
  gh api -X POST "repos/$GITHUB_REPOSITORY/git/refs" -f ref=refs/tags/v1 -f "sha=$target" >/dev/null ||
    fail "Cannot create v1."
  finish true "Created v1 at $TAG ($target)."
fi
current="$(peel "$object")"
[ "$current" != "$target" ] || finish false "v1 is already at $target."

if [ "$ALLOW_BACK" != true ]; then
  # Highest first, so the first tag on the v1 commit is the version of v1.
  versions="$(jq -r '.[].ref | ltrimstr("refs/tags/")' <<<"$refs" |
    { grep -E "^v1\.$version\.$version$" || true; } | sort -t. -k2,2nr -k3,3nr)"
  found=""
  for name in $versions; do
    object="$(ref_object "$name")"
    commit="$(peel "$object")"
    if [ "$commit" = "$current" ]; then
      found=$name
      break
    fi
  done
  [ -n "$found" ] || fail "v1 is at $current, which has no v1.x.y tag. Set allow-back to move it anyway."
  IFS=. read -r _ old_minor old_patch <<<"$found"
  IFS=. read -r _ minor patch <<<"$TAG"
  if ((minor < old_minor || (minor == old_minor && patch < old_patch))); then
    finish false "::notice::v1 stays at $found, which is higher than $TAG."
  fi
fi

gh api -X PATCH "repos/$GITHUB_REPOSITORY/git/refs/tags/v1" -f "sha=$target" -F force=true >/dev/null ||
  fail "Cannot move v1."
finish true "Moved v1 to $TAG ($target)."
