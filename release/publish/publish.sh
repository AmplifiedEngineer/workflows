#!/usr/bin/env bash
# MODE=draft uploads DIR to a draft release, MODE=publish publishes that draft. See action.yml.
set -euo pipefail
# Keeps the order of the checksum file the same on every runner.
export LC_ALL=C
shopt -s nullglob dotglob

sums=SHA256SUMS

fail() {
  echo "::error::$*" >&2
  exit 1
}

# Set drafts to the number of drafts for TAG. A published release stops the run.
read_release() {
  local listed
  listed="$(gh api --paginate "repos/$GH_REPO/releases" --jq '.[] | "\(.tag_name) \(.draft)"')" ||
    fail "Cannot list the releases of $GH_REPO."
  if grep -Fxq -- "$TAG false" <<<"$listed"; then
    fail "$TAG is already published."
  fi
  drafts="$(grep -Fxc -- "$TAG true" <<<"$listed" || true)"
  # gh picks a release by tag, so with two drafts it could publish the unchecked one.
  [ "$drafts" -le 1 ] || fail "$TAG has $drafts drafts, delete all but one."
}

# Set names to the files in DIR, without the checksum file.
read_files() {
  local path
  names=()
  for path in "$DIR"/*; do
    [ -f "$path" ] || fail "$path is not a file."
    [ "${path##*/}" = "$sums" ] || names+=("${path##*/}")
  done
  [ "${#names[@]}" -gt 0 ] || fail "There are no files in $DIR."
}

checksum() {
  if command -v sha256sum >/dev/null; then
    sha256sum -- "$@"
  else
    shasum -a 256 -- "$@"
  fi
}

draft() {
  local notes
  echo "Writing $DIR/$sums"
  (cd "$DIR" && checksum "${names[@]}" > "$sums") || fail "Cannot write $DIR/$sums."
  if [ "$drafts" = 0 ]; then
    echo "Creating the draft release $TAG"
    notes=(--generate-notes)
    [ -z "$NOTES_FILE" ] || notes=(--notes-file "$NOTES_FILE")
    gh release create "$TAG" --draft --verify-tag --title "${TITLE:-$TAG}" "${notes[@]}" ||
      fail "Cannot create the draft release $TAG."
  else
    echo "Reusing the draft release $TAG"
  fi
  echo "Uploading the files of $DIR"
  gh release upload "$TAG" "${names[@]/#/$DIR/}" "$DIR/$sums" --clobber || fail "Cannot upload to $TAG."
}

publish() {
  local assets wanted name
  [ "$drafts" = 1 ] || fail "$TAG has no draft release."
  [ -f "$DIR/$sums" ] || fail "There is no $DIR/$sums, run draft mode first."
  echo "Checking the assets of $TAG"
  assets="$(gh release view "$TAG" --json assets --jq '.assets[].name')" ||
    fail "Cannot list the assets of $TAG."
  wanted="$(printf '%s\n' "${names[@]}" "$sums")"
  # A reused draft can hold files nobody verified, so the two lists must be equal.
  [ "$(sort <<<"$assets")" = "$(sort <<<"$wanted")" ] ||
    fail "The assets of $TAG are not the files of $DIR: ${assets//$'\n'/ }."
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  gh release download "$TAG" -D "$work" || fail "Cannot download the assets of $TAG."
  for name in "${names[@]}" "$sums"; do
    cmp -s "$DIR/$name" "$work/$name" || fail "The asset $name of $TAG differs from $DIR/$name."
  done
  echo "Publishing $TAG"
  gh release edit "$TAG" --draft=false --latest || fail "Cannot publish $TAG."
}

[[ "$MODE" =~ ^(draft|publish)$ ]] || fail "MODE is '$MODE', want draft or publish."
echo "Reading the release state of $TAG"
read_release
read_files
"$MODE"
echo "Done: $MODE $TAG."
