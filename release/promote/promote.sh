#!/usr/bin/env bash
# Download the files CI built for the tagged commit into DIR and verify them. See action.yml.
set -euo pipefail

gate_job=release-gate
signer_workflow=AmplifiedEngineer/workflows/.github/workflows/rust-build.yml
source_ref=refs/heads/main
# The one target whose binary runs on the Linux runner.
runnable_target=x86_64-unknown-linux-musl
number='(0|[1-9][0-9]*)'

fail() {
  echo "::error::$*" >&2
  exit 1
}

api() {
  gh api --paginate "repos/$GITHUB_REPOSITORY/$1" --jq "$2"
}

check_not_published() {
  local published
  published="$(api releases '.[] | select(.draft == false) | .tag_name')" ||
    fail "Cannot list the releases of $GITHUB_REPOSITORY."
  if grep -Fxq -- "$GITHUB_REF_NAME" <<<"$published"; then
    fail "$GITHUB_REF_NAME is already published."
  fi
}

# Set run_id to the newest push run of main for this commit whose gate job passed.
find_run() {
  local runs id gate
  runs="$(api "actions/workflows/$WORKFLOW/runs?head_sha=$GITHUB_SHA&branch=main&event=push&per_page=100" \
    '.workflow_runs[] | "\(.created_at) \(.id)"')" || fail "Cannot list the runs of $WORKFLOW."
  while read -r _ id; do
    [ -n "$id" ] || continue
    gate="$(api "actions/runs/$id/jobs?per_page=100" \
      ".jobs[] | select(.name == \"$gate_job\" and .conclusion == \"success\") | .id")" ||
      fail "Cannot list the jobs of run $id."
    if [ -n "$gate" ]; then
      run_id=$id
      return
    fi
  done < <(sort -r <<<"$runs")
  fail "No $WORKFLOW run on main for $GITHUB_SHA has a successful $gate_job job."
}

check_artifacts() {
  local listed target name
  listed="$(api "actions/runs/$run_id/artifacts?per_page=100" '.artifacts[] | "\(.name) \(.expired)"')" ||
    fail "Cannot list the artifacts of run $run_id."
  for target in "${triples[@]}"; do
    name="release-$PACKAGE-$target"
    grep -Fxq -- "$name false" <<<"$listed" && continue
    grep -Fxq -- "$name true" <<<"$listed" && fail "$name: artifacts expired, release a new version."
    fail "Run $run_id has no artifact $name."
  done
}

count_files() {
  find "$DIR" ! -type d | wc -l
}

download() {
  local target name before
  # A file left over from before would be released along with the verified ones.
  if [ -e "$DIR" ] && { [ ! -d "$DIR" ] || [ -n "$(ls -A "$DIR")" ]; }; then
    fail "$DIR is not empty."
  fi
  mkdir -p "$DIR"
  for target in "${triples[@]}"; do
    name="release-$PACKAGE-$target"
    echo "Downloading $name from run $run_id"
    before="$(count_files)"
    gh run download "$run_id" -R "$GITHUB_REPOSITORY" -n "$name" -D "$DIR" || fail "Cannot download $name."
    [ "$(count_files)" -gt "$before" ] || fail "The download of $name is empty."
  done
}

verify() {
  local file
  while IFS= read -r -d '' file; do
    echo "Verifying the attestation of $file"
    gh attestation verify "$file" --repo "$GITHUB_REPOSITORY" --signer-workflow "$signer_workflow" \
      --source-ref "$source_ref" --source-digest "$GITHUB_SHA" ||
      fail "The attestation of $file does not verify."
  done < <(find "$DIR" ! -type d -print0)
}

check_version() {
  local asset members reported
  asset="$DIR/$BIN-$version-$runnable_target"
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  if [ -f "$asset" ]; then
    cp "$asset" "$work/$BIN"
  elif [ -f "$asset.tar.gz" ]; then
    members="$(tar -tzf "$asset.tar.gz")" || fail "Cannot read $asset.tar.gz."
    [ "$members" = "$BIN" ] || fail "$asset.tar.gz must hold only $BIN."
    tar -xzf "$asset.tar.gz" -C "$work" "$BIN" || fail "Cannot extract $asset.tar.gz."
  else
    fail "There is no $asset or $asset.tar.gz."
  fi
  chmod +x "$work/$BIN"
  # The binary under test gets no token.
  reported="$(env -u GH_TOKEN "$work/$BIN" --version)" || fail "$BIN --version failed."
  [ "$reported" = "$BIN $version" ] || fail "$BIN --version printed '$reported', want '$BIN $version'."
}

[[ "$GITHUB_REF_NAME" =~ ^v$number\.$number\.$number$ ]] ||
  fail "Tag '$GITHUB_REF_NAME' is not of the form vX.Y.Z."
version=${GITHUB_REF_NAME#v}

listed_targets="$(jq -er 'if type == "array" and length > 0 and
    all(type == "string" and test("^[A-Za-z0-9_.-]+$"))
  then .[] else error("not a list of triples") end' <<<"$TARGETS")" ||
  fail "targets must be a non-empty JSON list of Rust triples."
triples=()
while IFS= read -r target; do
  triples+=("$target")
done <<<"$listed_targets"

echo "Checking that $GITHUB_REF_NAME is not published"
check_not_published
echo "Looking for a $WORKFLOW run with a successful $gate_job for $GITHUB_SHA"
find_run
echo "Checking the artifacts of run $run_id"
check_artifacts
echo "Downloading into $DIR"
download
echo "Verifying the files in $DIR"
verify
if printf '%s\n' "${triples[@]}" | grep -Fxq "$runnable_target"; then
  echo "Checking the version of the $runnable_target binary"
  check_version
fi
echo "version=$version" >> "$GITHUB_OUTPUT"
echo "The files of $GITHUB_REF_NAME are in $DIR."
