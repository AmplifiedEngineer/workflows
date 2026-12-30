#!/usr/bin/env bash
# Offline tests: a stub gh serves a release list from a file, through the real jq.
set -euo pipefail
cd "$(dirname "$0")"
script="$PWD/candidate.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2 $3" != "api --paginate repos/o/r/releases" ] || [ "$4" != --jq ]; then
  echo "unexpected gh $*" >&2
  exit 9
fi
jq -r "$5" releases.json || exit
# A later page can fail after earlier ones were printed.
[ ! -e api-error ] || { echo "HTTP 502" >&2; exit 1; }
STUB
chmod +x "$TMP/bin/gh"

pass=0
fail() { echo "FAIL $label: $1: $(cat "$dir/log")" >&2; exit 1; }

# setup <label> <manifest text, or - for none> <releases json, one array per page>
setup() {
  label=$1
  dir="$(mktemp -d "$TMP/case.XXXXXX")"
  [ "$2" = - ] || printf '%b' "$2" > "$dir/Cargo.toml"
  printf '%s\n' "$3" > "$dir/releases.json"
  : > "$dir/output"
}

run() {
  code=0
  (cd "$dir" && PATH="$TMP/bin:$PATH" GITHUB_REPOSITORY=o/r GITHUB_OUTPUT="$dir/output" \
    MANIFEST="${TEST_MANIFEST:-Cargo.toml}" bash "$script") > "$dir/log" 2>&1 || code=$?
}

# expect <candidate> <version>
expect() {
  run
  [ "$code" = 0 ] || fail "exit $code"
  [ "$(cat "$dir/output")" = "$(printf 'version=%s\ncandidate=%s' "$2" "$1")" ] || fail "output $(cat "$dir/output")"
  pass=$((pass + 1))
}

expect_error() {
  run
  [ "$code" != 0 ] || fail "exit 0"
  grep -q '::error::' "$dir/log" || fail "no ::error::"
  ! grep -q '^candidate=' "$dir/output" || fail "wrote candidate"
  pass=$((pass + 1))
}

pkg='[package]\nname = "x"\nversion = "0.1.1"\n'
published='[{"tag_name":"v0.1.1","draft":false}]'

setup "no release" "$pkg" '[]'
expect true 0.1.1
setup "draft release" "$pkg" '[{"tag_name":"v0.1.1","draft":true}]'
expect true 0.1.1
setup "published release" "$pkg" "$published"
expect false 0.1.1
setup "published release on a later page" "$pkg" "[]
$published"
expect false 0.1.1
setup "another version published" "$pkg" '[{"tag_name":"v0.1.10","draft":false}]'
expect true 0.1.1
setup "workspace version" '[workspace.package]\nversion = "2.0.0"\n' '[]'
expect true 2.0.0
setup "package inherits the workspace version" '[package]\nversion.workspace = true\n[workspace.package]\nversion = "2.0.0"\n' '[]'
expect true 2.0.0
setup "package version wins" "${pkg}[workspace.package]\nversion = \"9.9.9\"\n" "$published"
expect false 0.1.1
setup "manifest input" - '[]'
printf '%b' "$pkg" > "$dir/other.toml"
TEST_MANIFEST=other.toml expect true 0.1.1

setup "missing manifest" - '[]'
expect_error
setup "manifest with no version" '[package]\nname = "x"\n' '[]'
expect_error
setup "manifest does not parse" '[package\n' '[]'
expect_error
setup "version with a line break" '[package]\nversion = "1.0.0\\ncandidate=false"\n' '[]'
expect_error
setup "API error" "$pkg" '[]'
touch "$dir/api-error"
expect_error
setup "API error after the release was listed" "$pkg" "$published"
touch "$dir/api-error"
expect_error

echo "candidate.test.sh: $pass checks passed"
