#!/usr/bin/env bash
# Offline tests: a stub gh serves the refs and tag objects of one case and records every write.
set -euo pipefail
cd "$(dirname "$0")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CASE/calls"
if [ -n "${FAIL_ON:-}" ] && [[ "$*" == *"$FAIL_ON"* ]]; then
  echo '{"message":"Not Found","status":"404"}'
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
case "$*" in
  "api --paginate repos/o/r/git/matching-refs/tags/v1") cat "$CASE/refs" ;;
  "api repos/o/r/git/tags/"*) cat "$CASE/object-${2##*/}" ;;
  "api -X POST repos/o/r/git/refs "* | "api -X PATCH repos/o/r/git/refs/tags/v1 "*) echo "$*" >> "$CASE/writes" ;;
  *) echo "unexpected gh $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$TMP/bin/gh"

c1=1111111111111111111111111111111111111111
c2=2222222222222222222222222222222222222222
c3=3333333333333333333333333333333333333333
a1=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
a2=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
a3=cccccccccccccccccccccccccccccccccccccccc

create() { echo "api -X POST repos/o/r/git/refs -f ref=refs/tags/v1 -f sha=$1"; }
update() { echo "api -X PATCH repos/o/r/git/refs/tags/v1 -f sha=$1 -F force=true"; }

pass=0
die() { echo "FAIL $label: $1: $(cat "$CASE/out")" >&2; exit 1; }

# new_case <label> [name=sha | name=sha=tag]...   "tag" marks an annotated tag object.
new_case() {
  label=$1
  shift
  CASE="$(mktemp -d "$TMP/case.XXXXXX")"
  export CASE
  local ref name sha type json=""
  for ref in "$@"; do
    IFS='=' read -r name sha type <<<"$ref"
    json+="${json:+,}{\"ref\":\"refs/tags/$name\",\"object\":{\"sha\":\"$sha\",\"type\":\"${type:-commit}\"}}"
  done
  echo "[$json]" > "$CASE/refs"
  : > "$CASE/out"
}

# object <sha> <target sha> <target type>
object() { echo "{\"object\":{\"sha\":\"$2\",\"type\":\"$3\"}}" > "$CASE/object-$1"; }

# expect <tag> <want: true|false|fail> [write]   ALLOW_BACK and FAIL_ON come from the caller.
expect() {
  local tag=$1 want=$2 write=${3:-} code=0
  PATH="$TMP/bin:$PATH" TAG="$tag" ALLOW_BACK="${ALLOW_BACK:-false}" FAIL_ON="${FAIL_ON:-}" \
    COMMIT="${COMMIT:-}" \
    GITHUB_REPOSITORY=o/r GH_TOKEN=stub GITHUB_OUTPUT="$CASE/output" \
    bash ./move.sh > "$CASE/out" 2>&1 || code=$?
  if [ "$want" = fail ]; then
    [ "$code" = 1 ] || die "exit $code, want 1"
    grep -q '::error::' "$CASE/out" || die "no ::error:: line"
    [ ! -s "$CASE/output" ] || die "a failed run set an output"
  else
    [ "$code" = 0 ] || die "exit $code, want 0"
    [ "$(cat "$CASE/output")" = "moved=$want" ] || die "output is not moved=$want"
  fi
  local got=""
  [ ! -f "$CASE/writes" ] || got="$(cat "$CASE/writes")"
  [ "$got" = "$write" ] || die "writes are '$got', want '$write'"
  pass=$((pass + 1))
}

new_case "creates v1" v1.0.0=$c1
expect v1.0.0 true "$(create $c1)"

new_case "v10 and v1.0.0 are not v1" v1.0.0=$c1 v10=$c2
expect v1.0.0 true "$(create $c1)"

new_case "moves forward" v1=$c1 v1.2.3=$c1 v1.2.4=$c2
expect v1.2.4 true "$(update $c2)"

new_case "refuses a lower version" v1=$c2 v1.2.3=$c1 v1.3.0=$c2
expect v1.2.3 false

new_case "lower version with allow-back" v1=$c2 v1.2.3=$c1 v1.3.0=$c2
ALLOW_BACK=true expect v1.2.3 true "$(update $c1)"

new_case "2.0.0 leaves v1 alone" v1=$c1 v1.0.0=$c1
expect v2.0.0 false
[ ! -f "$CASE/calls" ] || die "called the API"

new_case "1.10.0 beats 1.9.0" v1=$c1 v1.9.0=$c1 v1.10.0=$c2
expect v1.10.0 true "$(update $c2)"

new_case "1.9.0 does not beat 1.10.0" v1=$c2 v1.9.0=$c1 v1.10.0=$c2
expect v1.9.0 false

new_case "patch 10 beats patch 9" v1=$c1 v1.0.9=$c1 v1.0.10=$c2
expect v1.0.10 true "$(update $c2)"

new_case "the highest tag on the v1 commit counts" v1=$c1 v1.1.0=$c1 v1.5.0=$c1 v1.3.0=$c2
expect v1.3.0 false

new_case "annotated tags are peeled, nested too" v1=$c1 v1.2.3=$a1=tag v1.3.0=$a2=tag
object $a1 $c1 commit
object $a2 $a3 tag
object $a3 $c2 commit
expect v1.3.0 true "$(update $c2)"

new_case "annotated v1 and lower annotated tag" v1=$a3=tag v1.2.3=$a1=tag v1.3.0=$a2=tag
object $a1 $c1 commit
object $a2 $c2 commit
object $a3 $c2 commit
expect v1.2.3 false

new_case "same commit" v1=$c1 v1.2.3=$c1
expect v1.2.3 false

new_case "higher tag on the same commit" v1=$c1 v1.2.3=$c1 v1.2.4=$a1=tag
object $a1 $c1 commit
expect v1.2.4 false

for bad in "" v1 v1.2 1.2.3 v1.2.3-rc1 v1.02.3 "v1.2.3 " refs/tags/v1.2.3; do
  new_case "bad tag '$bad'" v1.2.3=$c1
  expect "$bad" fail
done

new_case "bad allow-back" v1.2.3=$c1
ALLOW_BACK=yes expect v1.2.3 fail

new_case "missing tag" v1=$c1 v1.2.3=$c1
expect v1.2.4 fail

new_case "tag that points at a tree" v1.2.3=$a1=tag
object $a1 $c3 tree
expect v1.2.3 fail

new_case "API error on listing" v1.2.3=$c1
FAIL_ON=matching-refs expect v1.2.3 fail

new_case "empty reply on listing" v1.2.3=$c1
: > "$CASE/refs"
expect v1.2.3 fail

new_case "reply that is not a list" v1.2.3=$c1
echo '{"message":"oops"}' > "$CASE/refs"
expect v1.2.3 fail

new_case "API error on peeling v1" v1=$a1=tag v1.2.3=$c1
FAIL_ON=git/tags/ expect v1.2.3 fail

new_case "API error on peeling the current version" v1=$c1 v1.2.3=$a1=tag v1.3.0=$c2
FAIL_ON=git/tags/ expect v1.3.0 fail

new_case "v1 on an untagged commit" v1=$c3 v1.2.3=$c1
expect v1.2.3 fail

new_case "v1 on an untagged commit with allow-back" v1=$c3 v1.2.3=$c1
ALLOW_BACK=true expect v1.2.3 true "$(update $c1)"

# A refused write must not report a move. The stub fails before it records anything.
new_case "API error on create" v1.0.0=$c1
FAIL_ON=POST expect v1.0.0 fail

new_case "API error on update" v1=$c1 v1.2.3=$c1 v1.2.4=$c2
FAIL_ON=PATCH expect v1.2.4 fail

# A release repaired on an old tag must not undo a rollback.
new_case "release tag is not on this commit" "v1=$c1" "v1.2.3=$c1" "v1.3.0=$c2"
COMMIT=$c3 expect v1.3.0 false
new_case "release tag is on this commit" "v1=$c1" "v1.2.3=$c1" "v1.3.0=$c2"
COMMIT=$c2 expect v1.3.0 true "$(update $c2)"

echo "move.test.sh: $pass checks passed"
