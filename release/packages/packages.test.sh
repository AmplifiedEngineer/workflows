#!/usr/bin/env bash
# Offline tests: a stub gh records its calls, and real git and jq do the rest.
set -euo pipefail
cd "$(dirname "$0")"
script="$PWD/packages.sh"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
# A marker file in $CASE makes one call fail or changes what it finds.
printf '%s\n' "$*" >> "$CASE/calls"
reply() { printf '%s' "$1" | jq -r "$2"; }
error() { echo "gh: $1" >&2; exit 1; }
case "$*" in
  "api -X GET repos/o/r/pulls -f head=o:release/x -f state=open --jq "*)
    if [ -e "$CASE/pr-open" ]; then reply '[{"number":3}]' "${10}"; else reply '[]' "${10}"; fi ;;
  "api repos/o/r/git/ref/heads/release/x")
    [ ! -e "$CASE/lookup-error" ] || error "Server Error (HTTP 502)"
    [ -e "$CASE/leftover" ] || error "Not Found (HTTP 404)" ;;
  "api -X DELETE repos/o/r/git/refs/heads/release/x") ;;
  "api repos/o/r --jq "*) reply '{"default_branch":"trunk"}' "$4" ;;
  "api -X POST repos/o/r/git/refs "*) ;;
  "api graphql --input "*)
    cp "$4" "$CASE/commit.json"
    [ ! -e "$CASE/commit-error" ] || error "expected head oid did not match"
    if [ -e "$CASE/no-oid" ]; then
      reply '{"data":{"createCommitOnBranch":null}}' "$6"
    else
      reply '{"data":{"createCommitOnBranch":{"commit":{"oid":"abc"}}}}' "$6"
    fi ;;
  "api -X POST repos/o/r/pulls "*) reply '{"number":7}' "${!#}" ;;
  "pr merge 7 --repo o/r --auto --squash")
    [ ! -e "$CASE/merge-error" ] || error "Auto merge is not allowed for this repository" ;;
  *) echo "unexpected gh $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$TMP/bin/gh"

pass=0
fail() { echo "FAIL $label: $1: $(cat "$dir/log" "$dir/calls")" >&2; exit 1; }

# setup <label>: a checkout with one commit and no change.
setup() {
  label=$1
  dir="$(mktemp -d "$TMP/case.XXXXXX")"
  repo="$dir/repo"
  git init -q "$repo"
  printf 'old\n' > "$repo/modified.txt"
  printf 'gone\n' > "$repo/deleted.txt"
  printf 'moved\n' > "$repo/old name.txt"
  git -C "$repo" add -A
  git -C "$repo" commit -qm base
  head="$(git -C "$repo" rev-parse HEAD)"
  : > "$dir/calls"
}

change() { printf 'new\n' > "$repo/modified.txt"; }

run() {
  code=0
  (cd "$dir" && PATH="$TMP/bin:$PATH" CASE="$dir" GH_TOKEN=t REPO=o/r DIR=repo BRANCH=release/x \
    TITLE="chore: bump" BODY="@body line" bash "$script") > "$dir/log" 2>&1 || code=$?
}

called() { grep -qF -- "$1" "$dir/calls"; }
ok() { [ "$code" = 0 ] || fail "exit $code"; pass=$((pass + 1)); }
# wrote: any call that changes the repo on GitHub.
wrote() { grep -qE -- '-X (POST|DELETE)|^api graphql|^pr merge' "$dir/calls"; }

expect_failure() {
  run
  [ "$code" != 0 ] || fail "exit 0"
  grep -q '::error::' "$dir/log" || fail "no ::error::"
}

setup "opens a pull request with auto merge"
change
rm "$repo/deleted.txt"
mv "$repo/old name.txt" "$repo/new name.txt"
mkdir "$repo/sub"
printf '\0\377' > "$repo/sub/added.bin"
run
want="$(jq -n --arg head "$head" '{branch: {repositoryNameWithOwner: "o/r", branchName: "release/x"},
  message: {headline: "chore: bump"}, expectedHeadOid: $head,
  fileChanges: {
    additions: [{path: "modified.txt", contents: "bmV3Cg=="},
      {path: "new name.txt", contents: "bW92ZWQK"},
      {path: "sub/added.bin", contents: "AP8="}],
    deletions: [{path: "deleted.txt"}, {path: "old name.txt"}]}}')"
[ "$(jq -S .variables.input "$dir/commit.json")" = "$(jq -S . <<< "$want")" ] || fail "payload $(cat "$dir/commit.json")"
jq -e '.query | contains("createCommitOnBranch")' "$dir/commit.json" >/dev/null || fail "query"
called "api -X POST repos/o/r/git/refs -f ref=refs/heads/release/x -f sha=$head" || fail "branch"
called "api -X POST repos/o/r/pulls -f title=chore: bump -f head=release/x -f base=trunk -f body=@body line" || fail "pull request"
called "pr merge 7 --repo o/r --auto --squash" || fail "auto merge"
! called "-X DELETE" || fail "deleted a branch"
ok

setup "no change"
run
grep -q '::notice::' "$dir/log" || fail "no ::notice::"
[ ! -s "$dir/calls" ] || fail "called gh"
ok

setup "pull request already open"
change
touch "$dir/pr-open" "$dir/leftover"
run
grep -q '::notice::' "$dir/log" || fail "no ::notice::"
! wrote || fail "changed the repo"
ok

setup "leftover branch removed"
change
touch "$dir/leftover"
run
called "api -X DELETE repos/o/r/git/refs/heads/release/x" || fail "branch not deleted"
called "pr merge 7" || fail "auto merge"
ok

setup "API error on the branch lookup"
change
touch "$dir/lookup-error"
expect_failure
grep -q 'HTTP 502' "$dir/log" || fail "cause not shown"
! wrote || fail "changed the repo"
pass=$((pass + 1))

for marker in commit-error no-oid; do
  setup "commit failure: $marker"
  change
  touch "$dir/$marker"
  expect_failure
  ! called "repos/o/r/pulls -f title" || fail "opened a pull request"
  pass=$((pass + 1))
done

setup "merge enable failure"
change
touch "$dir/merge-error"
expect_failure
pass=$((pass + 1))

echo "packages.test.sh: $pass checks passed"
