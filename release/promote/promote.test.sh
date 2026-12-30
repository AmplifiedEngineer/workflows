#!/usr/bin/env bash
# Offline tests: a stub gh serves the API from files in the case directory, through the real jq.
set -euo pipefail
cd "$(dirname "$0")"
script="$PWD/promote.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
unexpected() { echo "unexpected gh $*" >&2; exit 9; }
api_error() { [ ! -e "api-error-$1" ] || { echo "HTTP 502" >&2; exit 1; }; }
case "$1 $2" in
  "api --paginate")
    [ "$4" = --jq ] || unexpected "$@"
    case "$3" in
      repos/o/r/releases) name=releases ;;
      "repos/o/r/actions/workflows/$(cat workflow)/runs?head_sha=abc123&branch=main&event=push&per_page=100") name=runs ;;
      "repos/o/r/actions/runs/"*"/jobs?per_page=100") id=${3#*runs/}; name=jobs-${id%%/*} ;;
      "repos/o/r/actions/runs/7/artifacts?per_page=100") name=artifacts ;;
      *) unexpected "$@" ;;
    esac
    jq -r "$5" "$name.json" || exit
    # A later page can fail after earlier ones were printed.
    api_error "${name%%-*}"
    ;;
  "run download")
    [ "$3 $4 $5 $6 $8" = "7 -R o/r -n -D" ] || unexpected "$@"
    api_error download
    mkdir -p "$9"
    cp -R "uploaded/$7/." "$9/"
    ;;
  "attestation verify")
    file=$3
    shift 3
    want="--repo o/r --signer-workflow $(cat signer) --source-ref refs/heads/main --source-digest $(cat digest)"
    [ "$*" = "$want" ] || { echo "no matching attestation for $file" >&2; exit 1; }
    basename "$file" >> verified
    ;;
  *) unexpected "$@" ;;
esac
STUB
chmod +x "$TMP/bin/gh"

musl=x86_64-unknown-linux-musl
arm=aarch64-apple-darwin
pass=0
fail() { echo "FAIL $label: $1: $(cat "$dir/log")" >&2; exit 1; }

# binary <path> <version output>
binary() {
  printf '#!/usr/bin/env bash\n[ "$*" = --version ] && echo "%s"\n' "$2" > "$1"
}

artifacts() {
  printf '{"artifacts":[{"name":"release-pkg-%s","expired":%s},{"name":"release-pkg-%s","expired":false}]}\n' \
    "$musl" "${1:-false}" "$arm" > "$dir/artifacts.json"
}

# setup <label>: a release that passes. Each case then breaks one thing.
setup() {
  label=$1
  dir="$(mktemp -d "$TMP/case.XXXXXX")"
  mkdir -p "$dir/uploaded/release-pkg-$musl" "$dir/uploaded/release-pkg-$arm"
  binary "$dir/uploaded/release-pkg-$musl/tool-1.2.3-$musl" "tool 1.2.3"
  echo mac > "$dir/uploaded/release-pkg-$arm/tool-1.2.3-$arm"
  echo ci.yml > "$dir/workflow"
  echo AmplifiedEngineer/workflows/.github/workflows/rust-build.yml > "$dir/signer"
  echo abc123 > "$dir/digest"
  echo '[{"tag_name":"v1.2.2","draft":false}]' > "$dir/releases.json"
  echo '{"workflow_runs":[{"id":7,"created_at":"2026-01-01T00:00:00Z"}]}' > "$dir/runs.json"
  echo '{"jobs":[{"name":"release-gate","conclusion":"success"}]}' > "$dir/jobs-7.json"
  artifacts
  : > "$dir/output"
  : > "$dir/verified"
}

run() {
  code=0
  (cd "$dir" && PATH="$TMP/bin:$PATH" GITHUB_REPOSITORY=o/r GITHUB_SHA=abc123 \
    GITHUB_REF_NAME="${TEST_TAG:-v1.2.3}" GITHUB_OUTPUT="$dir/output" \
    TARGETS="${TEST_TARGETS:-[\"$musl\",\"$arm\"]}" PACKAGE=pkg BIN=tool \
    WORKFLOW="$(cat workflow)" DIR=dist bash "$script") > "$dir/log" 2>&1 || code=$?
}

expect_ok() {
  run
  [ "$code" = 0 ] || fail "exit $code"
  [ "$(cat "$dir/output")" = version=1.2.3 ] || fail "output $(cat "$dir/output")"
  [ "$(wc -l < "$dir/verified")" -eq 2 ] || fail "verified $(cat "$dir/verified")"
  pass=$((pass + 1))
}

# expect_error <text the error must hold>
expect_error() {
  run
  [ "$code" != 0 ] || fail "exit 0"
  grep -q "::error::.*$1" "$dir/log" || fail "no ::error:: with '$1'"
  [ ! -s "$dir/output" ] || fail "wrote output"
  pass=$((pass + 1))
}

tarball() {
  local from="$dir/uploaded/release-pkg-$musl"
  mv "$from/tool-1.2.3-$musl" "$dir/tool"
  chmod +x "$dir/tool"
  : > "$dir/extra"
  tar -czf "$from/tool-1.2.3-$musl.tar.gz" -C "$dir" "$@"
}

setup "all targets pass"
expect_ok
setup "tar.gz asset"
tarball tool
expect_ok
setup "tar.gz with another member"
tarball tool extra
expect_error "must hold only"
setup "tar.gz without the binary"
tarball extra
expect_error "must hold only"
setup "another workflow file"
echo build.yml > "$dir/workflow"
expect_ok
setup "older run holds the green gate"
echo '{"workflow_runs":[{"id":7,"created_at":"2026-01-01T00:00:00Z"}]}
{"workflow_runs":[{"id":8,"created_at":"2026-01-02T00:00:00Z"}]}' > "$dir/runs.json"
echo '{"jobs":[{"name":"release-gate","conclusion":"failure"}]}' > "$dir/jobs-8.json"
expect_ok
setup "newest green run wins"
echo '{"workflow_runs":[{"id":6,"created_at":"2025-01-01T00:00:00Z"},{"id":7,"created_at":"2026-01-01T00:00:00Z"}]}' > "$dir/runs.json"
cp "$dir/jobs-7.json" "$dir/jobs-6.json"
expect_ok
setup "gate on a later page of jobs"
echo '{"jobs":[{"name":"test","conclusion":"success"}]}
{"jobs":[{"name":"release-gate","conclusion":"success"}]}' > "$dir/jobs-7.json"
expect_ok

setup "missing target"
echo '{"artifacts":[{"name":"release-pkg-'"$musl"'","expired":false}]}' > "$dir/artifacts.json"
expect_error "release-pkg-$arm"
setup "expired artifacts"
artifacts true
expect_error "artifacts expired, release a new version"
setup "wrong signer"
echo other/repo/.github/workflows/build.yml > "$dir/signer"
expect_error attestation
setup "wrong source digest"
echo def456 > "$dir/digest"
expect_error attestation
setup "no run"
echo '{"workflow_runs":[]}' > "$dir/runs.json"
expect_error release-gate
for jobs in '{"name":"release-gate","conclusion":"failure"}' '{"name":"release-gate","conclusion":"skipped"}' \
  '{"name":"release-gate (preview)","conclusion":"success"}'; do
  setup "no green release-gate: $jobs"
  echo "{\"jobs\":[$jobs]}" > "$dir/jobs-7.json"
  expect_error release-gate
done
setup "version mismatch"
binary "$dir/uploaded/release-pkg-$musl/tool-1.2.3-$musl" "tool 1.2.2"
expect_error "tool 1.2.2"
setup "no asset with the expected name"
mv "$dir/uploaded/release-pkg-$musl/tool-1.2.3-$musl" "$dir/uploaded/release-pkg-$musl/other"
expect_error "tool-1.2.3-$musl"
setup "version checked for musl only"
TEST_TARGETS="[\"$arm\"]" run
[ "$code" = 0 ] || fail "exit $code"
pass=$((pass + 1))
setup "published release left untouched"
echo '[]
[{"tag_name":"v1.2.3","draft":false}]' > "$dir/releases.json"
expect_error "already published"
[ ! -e "$dir/dist" ] || fail "downloaded"
setup "draft release is not published"
echo '[{"tag_name":"v1.2.3","draft":true}]' > "$dir/releases.json"
expect_ok
for call in releases runs jobs artifacts download; do
  setup "API error on $call"
  touch "$dir/api-error-$call"
  expect_error Cannot
done
setup "empty download"
rm "$dir/uploaded/release-pkg-$arm/"*
expect_error empty
setup "dir not empty"
mkdir "$dir/dist"
touch "$dir/dist/old"
expect_error "not empty"
setup "tag is not a version"
TEST_TAG=main expect_error vX.Y.Z
for targets in '[]' '"x"' '[1]' 'nope'; do
  setup "bad targets $targets"
  TEST_TARGETS=$targets expect_error targets
done

echo "promote.test.sh: $pass checks passed"
