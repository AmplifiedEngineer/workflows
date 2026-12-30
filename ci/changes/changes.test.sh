#!/usr/bin/env bash
# Offline tests: a stub gh serves the file list and the file contents from the case's own directory.
set -euo pipefail
cd "$(dirname "$0")"
script="$PWD/changes.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CASE/calls"
filter="" prev=""
for arg in "$@"; do
  [ "$prev" != --jq ] || filter=$arg
  prev=$arg
done
case "$*" in
  *repos/o/r/pulls/7/files*) jq -rc "$filter" "$CASE/files.json" ;;
  *repos/o/r/compare/base...head*) jq -r "$filter" <<<'{"merge_base_commit":{"sha":"mergebase"}}' ;;
  *"Accept: application/vnd.github.raw"*repos/o/r/contents/*"?ref="*)
    all="$*"
    url=${all##*repos/o/r/contents/}
    cat "$CASE/${url##*\?ref=}/${url%%\?*}" ;;
  *) echo "unexpected gh $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$TMP/bin/gh"

pass=0
fail=0

new_case() {
  CASE="$(mktemp -d "$TMP/case.XXXXXX")"
  mkdir "$CASE/checkout" "$CASE/mergebase" "$CASE/head"
  echo '[]' > "$CASE/files.json"
}

# changed <path> [status] [previous path]
changed() {
  jq --arg f "$1" --arg s "${2:-modified}" --arg p "${3:-}" \
    '. + [{filename: $f, status: $s} + (if $p == "" then {} else {previous_filename: $p} end)]' \
    "$CASE/files.json" > "$CASE/files.next"
  mv "$CASE/files.next" "$CASE/files.json"
}

# cargo <path> <content at merge base> <content at head>
cargo() {
  changed "$1"
  mkdir -p "$(dirname "$CASE/mergebase/$1")" "$(dirname "$CASE/head/$1")"
  printf '%b' "$2" > "$CASE/mergebase/$1"
  printf '%b' "$3" > "$CASE/head/$1"
}

# expect <label> <want: true|false> [event]
expect() {
  local code=0 got
  : > "$CASE/output"
  (export CASE && cd "$CASE/checkout" && PATH="$TMP/bin:$PATH" GITHUB_OUTPUT="$CASE/output" \
    EVENT="${3:-pull_request}" REPO=o/r PR=7 BASE_SHA=base HEAD_SHA=head \
    IGNORE=$'*.md\ndocs/*\nLICENSE' bash "$script") > "$CASE/log" 2>&1 || code=$?
  got="$(cat "$CASE/output")"
  if [ "$code" = 0 ] && [ "$got" = "run=$2" ] && [ -z "$(ls -A "$CASE/checkout")" ]; then
    pass=$((pass + 1))
  else
    echo "FAIL $1: exit $code, output '$got', want run=$2; checkout: '$(ls -A "$CASE/checkout")'" >&2
    sed 's/^/    /' "$CASE/log" >&2
    fail=$((fail + 1))
  fi
}

toml() { printf '[workspace]\\nmembers = ["a"]\\n[workspace.package]\\nversion = "%s"\\n[workspace.dependencies]\\nserde = "%s"\\n' "$1" "$2"; }
# lock <local version> <registry version>
lock() { printf 'version = 3\\n[[package]]\\nname = "a"\\nversion = "%s"\\ndependencies = ["serde"]\\n[[package]]\\nname = "serde"\\nversion = "%s"\\nsource = "registry+x"\\n' "$1" "$2"; }
version_bump() {
  cargo Cargo.toml "$(toml 1.0.0 1)" "$(toml 1.1.0 1)"
  cargo Cargo.lock "$(lock 1.0.0 1.0.0)" "$(lock 1.1.0 1.0.0)"
}

new_case; expect "a push" true push
[ ! -e "$CASE/calls" ] || { echo "FAIL a push: called gh" >&2; fail=$((fail + 1)); }

new_case; changed README.md; changed docs/a/b.txt added; expect "docs only" false
new_case; expect "no files" true
new_case; changed docs/lib.rs renamed src/lib.rs; expect "source renamed into docs" true
new_case; changed docs/b.md renamed docs/a.md; expect "docs renamed" false

new_case; version_bump; expect "version only" false
new_case; version_bump; changed CHANGELOG.md; expect "version only and a changelog" false
new_case; cargo crates/a/Cargo.toml '[package]\nname = "a"\nversion = "1.0.0"\n' '[package]\nname = "a"\nversion = "2.0.0" # new\n'
cargo Cargo.lock "$(lock 1.0.0 1.0.0)" "$(lock 2.0.0 1.0.0)"; expect "package version in a member" false
new_case; cargo Cargo.toml "$(toml 1.0.0 1)" "$(toml 1.1.0 1)"; expect "version bump without Cargo.lock" true
new_case; cargo Cargo.toml "$(toml 1.0.0 1)" "$(toml 1.1.0 1)"; cargo Cargo.lock "$(lock 1.0.0 1.0.0)" "$(lock 1.0.5 1.0.0)"
expect "Cargo.lock holds another version" true
new_case; jq -n '[range(3000) | {filename: "docs/\(.).md", status: "added"}]' > "$CASE/files.json"
expect "a file list cut short by the API" true

new_case; cargo Cargo.toml "$(toml 1.0.0 1)" "$(toml 1.1.0 2)"; expect "dependency change in Cargo.toml" true
new_case; cargo Cargo.lock "$(lock 1.0.0 1.0.0)" "$(lock 1.1.0 1.0.1)"; expect "dependency change in Cargo.lock" true
new_case; cargo Cargo.lock "$(lock 1.0.0 1.0.0)" "$(lock 1.0.0 2.0.0)"; expect "version of a package with a source" true
new_case; cargo Cargo.toml '[package]\nversion = "1.0.0"\nedition = "2021"\n' '[package]\nversion = "1.1.0"\nedition = "2024"\n'
expect "another Cargo.toml key" true
new_case; cargo Cargo.toml '[package]\nversion = "1.0.0"\n' '[package]\nversion.workspace = true\n'
expect "version becomes inherited" true
new_case; cargo Cargo.toml '[profile.release]\ndebug = true\n' '[profile.release]\ndebug = 1\n'
expect "a boolean becomes a number" true
new_case; cargo Cargo.toml '[features]\ndefault = ["a", "b"]\n' '[features]\ndefault = ["b", "a"]\n'
expect "list order" true

new_case; version_bump; changed src/lib.rs; expect "a source file changed too" true
new_case; version_bump; changed b/Cargo.toml added; expect "added Cargo.toml" true
new_case; version_bump; changed b/Cargo.toml removed; expect "removed Cargo.toml" true
new_case; version_bump; changed b/Cargo.toml renamed c/Cargo.toml; expect "renamed Cargo.toml" true

new_case; version_bump; rm "$CASE/head/Cargo.lock"; expect "API error on contents" true
new_case; version_bump; rm "$CASE/mergebase/Cargo.toml"; expect "API error at the merge base" true
new_case; cargo Cargo.toml '[package\n' '[package\n'; expect "parse error" true
new_case; rm "$CASE/files.json"; expect "API error on the file list" true

echo "changes.test.sh: $pass checks passed, $fail failed"
[ "$fail" = 0 ]
