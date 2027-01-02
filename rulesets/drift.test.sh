#!/usr/bin/env bash
# Offline tests: a stub gh serves repos from a temp folder, one sub folder per repo.
set -euo pipefail
cd "$(dirname "$0")"
RULESETS="$PWD"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
owner=acme
shared=workflows

# The stub answers the calls drift.sh makes. FIXTURES/<repo>/ holds each repo's files, and a repo
# with a file named no-rulesets has none.
cat > "$TMP/gh" <<'STUB'
#!/usr/bin/env bash
args=("$@")
jq_expr=""
path=""
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[$i]}" in
    --jq) jq_expr="${args[$((i + 1))]}" ;;
    orgs/* | repos/*) path="${args[$i]}" ;;
  esac
done
path="${path%%\?*}"
emit() { if [ -n "$jq_expr" ]; then jq -r "$jq_expr"; else cat; fi; }
case "$path" in
  orgs/*/repos)
    jq -n --arg names "$(ls "$FIXTURES")" '$names | split("\n") | map({name: ., archived: false, fork: false})' | emit ;;
  repos/*/*/rulesets)
    repo="${path#repos/*/}"; repo="${repo%%/*}"
    [ ! -e "$FIXTURES/$repo/no-rulesets" ] || { echo '[]' | emit; exit 0; }
    echo '[{"id":1,"name":"main"},{"id":2,"name":"release"}]' | jq '[.[] | {id, name: (if .id == 1 then "PLACEHOLDER_MAIN" else "PLACEHOLDER_RELEASE" end)}]' | emit ;;
  repos/*/*/rulesets/*)
    case "${path##*/}" in 1) cat "$RULESETS/main.json" ;; *) cat "$RULESETS/release.json" ;; esac ;;
  repos/*/*/contents/*)
    repo="${path#repos/*/}"; repo="${repo%%/*}"
    sub="${path#repos/*/*/contents/}"
    target="$FIXTURES/$repo/$sub"
    if [ -d "$target" ]; then
      for f in "$target"/*; do
        [ -e "$f" ] || continue
        if [ -d "$f" ]; then t=dir; else t=file; fi
        printf '%s\t%s\n' "$(basename "$f")" "$t"
      done | jq -R 'split("\t") | {name: .[0], type: .[1]}' | jq -s . | emit
    elif [ -f "$target" ]; then
      cat "$target"
    else
      echo "gh: Not Found (HTTP 404)" >&2; exit 1
    fi ;;
  *) echo "unexpected gh $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$TMP/gh"
main_name="$(jq -r .name main.json)"
release_name="$(jq -r .name release.json)"
stub="$(<"$TMP/gh")"
stub="${stub//PLACEHOLDER_MAIN/$main_name}"
printf "%s\n" "${stub//PLACEHOLDER_RELEASE/$release_name}" > "$TMP/gh"

pass=0
sha=0123456789abcdef0123456789abcdef01234567
FIXTURES="$TMP/fx"

# fresh: an empty world with the shared repo holding one reusable workflow and one action.
fresh() {
  rm -rf "$FIXTURES"
  mkdir -p "$FIXTURES/$shared/.github/workflows" "$FIXTURES/$shared/ci/gate"
  printf 'on:\n  workflow_call:\njobs: {}\n' > "$FIXTURES/$shared/.github/workflows/rust-test.yml"
  printf 'on: push\njobs: {}\n' > "$FIXTURES/$shared/.github/workflows/release.yml"
  printf 'name: gate\n' > "$FIXTURES/$shared/ci/gate/action.yml"
  printf 'on:\n  workflow_call:\njobs: {}\n' > "$FIXTURES/$shared/.github/workflows/fast-checks.yml"
  printf 'on:\n  workflow_call:\njobs: {}\n' > "$FIXTURES/$shared/.github/workflows/osv-scan.yml"
  # The shared repo runs its own scanners through a local call, as its check.yml does.
  printf 'on: push\njobs:\n  fast:\n    uses: ./.github/workflows/fast-checks.yml\n' \
    > "$FIXTURES/$shared/.github/workflows/check.yml"
}

# scanned <repo>: a workflow that calls the shared fast-checks, so the repo has no scanner finding.
scanned() {
  workflow "$1" scan.yml <<YAML
on: push
jobs:
  fast:
    uses: $owner/$shared/.github/workflows/fast-checks.yml@v1
YAML
}

# workflow <repo> <file> <<yaml
workflow() {
  mkdir -p "$FIXTURES/$1/.github/workflows"
  cat > "$FIXTURES/$1/.github/workflows/$2"
}

# run <label> <want exit> <want output substring or empty for none> [not:<substring>]
run() {
  local label=$1 want=$2 needle=$3 code=0
  RULESETS="$RULESETS" FIXTURES="$FIXTURES" PATH="$TMP:$PATH" bash ./drift.sh "$owner" > "$TMP/out" 2>&1 || code=$?
  [ "$code" = "$want" ] || { echo "FAIL $label: exit $code, want $want: $(cat "$TMP/out")" >&2; exit 1; }
  if [ -z "$needle" ]; then
    [ ! -s "$TMP/out" ] || { echo "FAIL $label: want no output: $(cat "$TMP/out")" >&2; exit 1; }
  elif [[ "$needle" == not:* ]]; then
    ! grep -qF -- "${needle#not:}" "$TMP/out" || { echo "FAIL $label: unwanted '${needle#not:}': $(cat "$TMP/out")" >&2; exit 1; }
  else
    grep -qF -- "$needle" "$TMP/out" || { echo "FAIL $label: want '$needle': $(cat "$TMP/out")" >&2; exit 1; }
  fi
  pass=$((pass + 1))
}

ci_head='on: push
jobs:'

fresh
scanned app
run "a clean repo prints nothing" 0 ""

fresh
mkdir -p "$FIXTURES/app"
touch "$FIXTURES/app/no-rulesets"
run "a missing ruleset is still reported" 0 'app: the ruleset "'"$main_name"'" is missing'

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  fast:
    uses: $owner/$shared/.github/workflows/rust-test.yml@v1
  gate:
    uses: $owner/$shared/ci/gate@$sha # v1.1.0
YAML
run "v1 and a full SHA are fine" 0 ""

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  fast:
    uses: $owner/$shared/.github/workflows/rust-test.yml@v1.1.0
YAML
run "a version tag pin is flagged" 0 "app: .github/workflows/ci.yml pins $owner/$shared at v1.1.0, want v1 or a full SHA"

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  fast:
    uses: $owner/$shared/.github/workflows/rust-test.yml@main
YAML
run "a branch pin is flagged" 0 "pins $owner/$shared at main"

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  fast:
    uses: $owner/$shared/.github/workflows/rust-test.yml@v12
YAML
run "v12 is not v1" 0 "at v12"

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  fast:
    uses: $owner/$shared-other/x.yml@main
YAML
run "another repo with the same prefix is left alone" 0 ""

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  fast:
    uses: ./.github/workflows/rust-test.yml
YAML
run "a local copy of a shared workflow is flagged" 0 "app: .github/workflows/ci.yml uses a local copy of the shared workflow rust-test.yml"

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  fast:
    uses: ./.github/workflows/own.yml
YAML
run "a local workflow that is not shared is fine" 0 ""

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  fast:
    runs-on: ubuntu-latest
    steps:
      - uses: ./ci/gate
YAML
run "a local copy of a shared action is flagged" 0 "uses a local copy of the shared action gate"

fresh
workflow "$shared" ci.yml <<YAML
$ci_head
  fast:
    uses: ./.github/workflows/rust-test.yml
YAML
run "the shared repo may use its own files" 0 ""

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  build:
    runs-on: macos-15
    steps: []
  pr-gate:
    needs: [build]
    runs-on: ubuntu-latest
    steps: []
YAML
run "pr-gate that needs a macOS job is flagged" 0 "app: .github/workflows/ci.yml pr-gate needs the macOS or Windows job build"

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  build:
    runs-on: \${{ matrix.os }}
    strategy:
      matrix:
        os: [ubuntu-latest, windows-latest]
    steps: []
  pr-gate:
    needs: build
    runs-on: ubuntu-latest
    steps: []
YAML
run "a windows matrix behind a string needs is flagged" 0 "needs the macOS or Windows job build"

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  build:
    runs-on: [self-hosted, Windows]
    steps: []
  pr-gate:
    needs: [build]
    runs-on: ubuntu-latest
    steps: []
YAML
run "a runs-on list with Windows is flagged" 0 "needs the macOS or Windows job build"

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  build:
    runs-on: macos-15
    steps: []
  lint:
    runs-on: ubuntu-latest
    steps: []
  pr-gate:
    needs: [lint]
    runs-on: ubuntu-latest
    steps: []
  release-gate:
    needs: [lint, build]
    runs-on: ubuntu-latest
    steps: []
YAML
run "release-gate may need macOS and pr-gate may skip it" 0 ""

fresh
scanned app
workflow app ci.yml <<YAML
$ci_head
  build:
    runs-on: macos-15
    steps: []
YAML
run "a workflow with no pr-gate is fine" 0 ""

fresh
scanned app
printf 'jobs: [\n' | workflow app broken.yml
run "a file that does not parse is reported" 0 "app: .github/workflows/broken.yml is not valid YAML"

fresh
mkdir -p "$FIXTURES/app"
run "a repo with no workflow is flagged" 0 "app: no workflow calls fast-checks.yml, so betterleaks and zizmor do not run"

fresh
workflow app ci.yml <<YAML
$ci_head
  zizmor:
    uses: $owner/$shared/.github/workflows/zizmor.yml@v1
YAML
run "zizmor alone is not fast-checks" 0 "app: no workflow calls fast-checks.yml"

fresh
workflow app ci.yml <<YAML
$ci_head
  # fast-checks: $owner/$shared/.github/workflows/fast-checks.yml@v1
  other:
    name: uses fast-checks.yml
    runs-on: ubuntu-latest
    steps: []
YAML
run "a comment or a name does not count as a call" 0 "app: no workflow calls fast-checks.yml"

fresh
workflow app ci.yml <<YAML
$ci_head
  fast:
    uses: $owner/$shared/.github/workflows/fast-checks.yml@$sha # v1.1.1
    with:
      rust: false
YAML
run "fast-checks pinned to a SHA counts" 0 ""

fresh
workflow app ci.yml <<YAML
$ci_head
  leaks:
    uses: ./.github/workflows/betterleaks.yml
YAML
run "a local betterleaks workflow counts" 0 ""

fresh
scanned app
run "fast-checks alone is enough for a repo with no crate" 0 "not:osv-scan"

fresh
scanned app
printf '[package]\nname = "app"\n' > "$FIXTURES/app/Cargo.toml"
run "a Rust repo with no osv-scan caller is flagged" 0 "app: has a Cargo.toml but no workflow calls osv-scan.yml"

fresh
scanned app
printf '[package]\nname = "app"\n' > "$FIXTURES/app/Cargo.toml"
workflow app osv.yml <<YAML
$ci_head
  osv:
    uses: $owner/$shared/.github/workflows/osv-scan.yml@v1
YAML
run "a Rust repo that calls osv-scan is fine" 0 ""

fresh
scanned app
printf '[package]\nname = "app"\n' > "$FIXTURES/app/Cargo.toml"
workflow app osv.yml <<YAML
$ci_head
  osv:
    uses: $owner/$shared/.github/workflows/osv-scan.yml@$sha # v1.1.1
YAML
run "osv-scan pinned to a SHA counts" 0 ""

fresh
scanned app
printf '[package]\nname = "app"\n' > "$FIXTURES/app/Cargo.toml"
workflow app osv.yml <<YAML
$ci_head
  # osv: $owner/$shared/.github/workflows/osv-scan.yml@v1
  osv:
    runs-on: ubuntu-latest
    steps: []
YAML
run "a comment does not count as an osv-scan call" 0 "app: has a Cargo.toml but no workflow calls osv-scan.yml"

fresh
mkdir -p "$FIXTURES/app"
printf '[package]\nname = "app"\n' > "$FIXTURES/app/Cargo.toml"
run "a Rust repo with no workflow at all is flagged for osv-scan" 0 "app: has a Cargo.toml but no workflow calls osv-scan.yml"

echo "drift.test.sh: $pass checks passed"
