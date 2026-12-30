#!/usr/bin/env bash
# Offline tests: a stub gh keeps one repository's releases in the case directory, through the real jq.
set -euo pipefail
cd "$(dirname "$0")"
script="$PWD/publish.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
unexpected() { echo "unexpected gh $*" >&2; exit 9; }
api_error() { [ ! -e "api-error-$1" ] || { echo "HTTP 502" >&2; exit 1; }; }
[ "$GH_REPO" = o/r ] || unexpected "no GH_REPO"
case "$1 $2" in
  "api --paginate")
    [ "$3 $4" = "repos/o/r/releases --jq" ] || unexpected "$@"
    jq -r "$5" releases.json || exit
    api_error list
    ;;
  "release view")
    [ "$3 $4 $5 $6" = "v1.0.0 --json assets --jq" ] || unexpected "$@"
    api_error view
    ls -A remote | jq -Rn '{assets: [inputs | {name: .}]}' | jq -r "$7"
    ;;
  "release create")
    shift 2
    echo "create $*" >> calls
    api_error create
    echo '[{"tag_name":"v1.0.0","draft":true}]' > releases.json
    ;;
  "release upload")
    [ "$3" = v1.0.0 ] || unexpected "$@"
    shift 3
    echo upload >> calls
    api_error upload
    clobber=false
    for arg; do
      if [ "$arg" = --clobber ]; then clobber=true; else cp "$arg" remote/; fi
    done
    [ "$clobber" = true ] || unexpected "upload without --clobber"
    ;;
  "release download")
    [ "$3 $4" = "v1.0.0 -D" ] || unexpected "$@"
    api_error download
    cp remote/* "$5/"
    ;;
  "release edit")
    shift 2
    [ "$*" = "v1.0.0 --draft=false --latest" ] || unexpected "$@"
    echo publish >> calls
    api_error edit
    ;;
  *) unexpected "$@" ;;
esac
STUB
chmod +x "$TMP/bin/gh"

pass=0
fail() { echo "FAIL $label: $1: $(cat "$dir/log")" >&2; exit 1; }

# setup <label> <releases json, one array per page>
setup() {
  label=$1
  dir="$(mktemp -d "$TMP/case.XXXXXX")"
  mkdir "$dir/dist"
  echo b > "$dir/dist/b.tar.gz"
  echo a > "$dir/dist/a"
  printf '%s\n' "$2" > "$dir/releases.json"
  mkdir "$dir/remote"
  : > "$dir/calls"
}

# run <mode>
run() {
  code=0
  (cd "$dir" && PATH="$TMP/bin:$PATH" GH_REPO=o/r MODE="$1" TAG=v1.0.0 DIR=dist \
    TITLE="${TEST_TITLE:-}" NOTES_FILE="${TEST_NOTES:-}" bash "$script") > "$dir/log" 2>&1 || code=$?
}

# expect_ok <mode> <calls>
expect_ok() {
  : > "$dir/calls"
  run "$1"
  [ "$code" = 0 ] || fail "exit $code"
  [ "$(cat "$dir/calls")" = "$(printf '%b' "$2")" ] || fail "calls $(cat "$dir/calls")"
  pass=$((pass + 1))
}

# expect_error <mode> <text the error must hold> [calls]
expect_error() {
  : > "$dir/calls"
  run "$1"
  [ "$code" != 0 ] || fail "exit 0"
  grep -q "::error::.*$2" "$dir/log" || fail "no ::error:: with '$2'"
  [ "$(cat "$dir/calls")" = "$(printf '%b' "${3:-}")" ] || fail "calls $(cat "$dir/calls")"
  pass=$((pass + 1))
}

create='create v1.0.0 --draft --verify-tag --title v1.0.0 --generate-notes'
draft='[{"tag_name":"v1.0.0","draft":true}]'
published='[{"tag_name":"v1.0.0","draft":false}]'

setup "draft then publish" '[{"tag_name":"v0.9.0","draft":false}]'
expect_ok draft "$create\nupload"
[ "$(sed 's/^[0-9a-f]\{64\}  //' "$dir/dist/SHA256SUMS")" = "$(printf 'a\nb.tar.gz')" ] ||
  fail "sums $(cat "$dir/dist/SHA256SUMS")"
(cd "$dir/dist" && shasum -a 256 -c SHA256SUMS > /dev/null) || fail "sums do not match"
[ "$(cd "$dir/remote" && printf "%s\n" * | sort)" = "$(printf 'SHA256SUMS\na\nb.tar.gz' | sort)" ] || fail "assets $(ls "$dir/remote")"
expect_ok publish publish

setup "title and notes file" '[]'
echo notes > "$dir/notes.md"
TEST_TITLE="Tool 1.0.0" TEST_NOTES=notes.md expect_ok draft \
  'create v1.0.0 --draft --verify-tag --title Tool 1.0.0 --notes-file notes.md\nupload'

setup "reused draft" "$draft"
echo stale > "$dir/dist/SHA256SUMS"
expect_ok draft upload
! grep -q SHA256SUMS "$dir/dist/SHA256SUMS" || fail "sums list themselves"

for mode in draft publish; do
  setup "published release, mode $mode" "[]
$published"
  expect_error "$mode" "already published"
  [ ! -e "$dir/dist/SHA256SUMS" ] || fail "wrote sums"

  setup "empty dir, mode $mode" "$draft"
  rm "$dir/dist/"*
  expect_error "$mode" "no files"

  setup "missing dir, mode $mode" "$draft"
  rm -r "$dir/dist"
  expect_error "$mode" "no files"

  setup "API error on list, mode $mode" '[]'
  touch "$dir/api-error-list"
  expect_error "$mode" "Cannot list"

  setup "two drafts, mode $mode" '[{"tag_name":"v1.0.0","draft":true},{"tag_name":"v1.0.0","draft":true}]'
  expect_error "$mode" "drafts"
done

setup "subdirectory in dir" '[]'
mkdir "$dir/dist/sub"
expect_error draft "not a file"
setup "create fails" '[]'
touch "$dir/api-error-create"
expect_error draft "Cannot create" "$create"
setup "upload fails" "$draft"
touch "$dir/api-error-upload"
expect_error draft "Cannot upload" upload

setup "publish without a release" '[]'
expect_error publish "no draft"
# A draft that matches dist, ready to publish.
drafted() {
  setup "$1" "$draft"
  (cd "$dir/dist" && shasum -a 256 a b.tar.gz > SHA256SUMS)
  cp "$dir/dist/"* "$dir/remote/"
}
drafted "publish with a missing asset"
rm "$dir/remote/b.tar.gz"
expect_error publish "assets"
drafted "publish with an extra asset"
echo x > "$dir/remote/extra"
expect_error publish "assets"
drafted "publish without the checksum asset"
rm "$dir/remote/SHA256SUMS"
expect_error publish "assets"
drafted "publish with a changed asset"
echo tampered > "$dir/remote/a"
expect_error publish "differs"
drafted "API error on assets"
touch "$dir/api-error-view"
expect_error publish "Cannot list the assets"
drafted "API error on download"
touch "$dir/api-error-download"
expect_error publish "Cannot download"
drafted "publish call fails"
touch "$dir/api-error-edit"
expect_error publish "Cannot publish" publish
setup "unknown mode" '[]'
expect_error delete "MODE"

echo "publish.test.sh: $pass checks passed"
