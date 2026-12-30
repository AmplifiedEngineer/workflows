#!/usr/bin/env bash
# Report whether the version in MANIFEST still lacks a published release. See action.yml.
set -euo pipefail

# -I keeps files in the caller's checkout from shadowing the standard library.
version="$(python3 -I - "$MANIFEST" <<'PY'
import sys
import tomllib

path = sys.argv[1]
try:
    with open(path, "rb") as f:
        manifest = tomllib.load(f)
except (OSError, ValueError) as e:
    sys.exit(f"::error::Cannot read {path}: {e}")


def version_of(*keys):
    node = manifest
    for key in keys:
        node = node.get(key) if isinstance(node, dict) else None
    return node if isinstance(node, str) else None


# With `version.workspace = true` the package version is a table, not a string.
version = version_of("package", "version") or version_of("workspace", "package", "version")
# A line break would let the manifest add its own lines to GITHUB_OUTPUT.
if not version or not version.isprintable():
    sys.exit(f"::error::{path} has no usable package.version or workspace.package.version")
print(version)
PY
)"

# The list includes drafts, which releases/tags/<tag> hides.
published="$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases" \
  --jq '.[] | select(.draft == false) | .tag_name')" || {
  echo "::error::Cannot list the releases of $GITHUB_REPOSITORY" >&2
  exit 1
}

candidate=true
if grep -Fxq -- "v$version" <<<"$published"; then
  candidate=false
fi
echo "v$version: candidate=$candidate"
printf 'version=%s\ncandidate=%s\n' "$version" "$candidate" >> "$GITHUB_OUTPUT"
