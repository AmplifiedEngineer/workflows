#!/usr/bin/env bash
# Write run=true|false to GITHUB_OUTPUT. See action.yml.
set -euo pipefail

run=true
if [ "$EVENT" = pull_request ]; then
  # A skipped build must be proven safe, so any failure builds. -I keeps the checkout off the import path.
  run="$(python3 -I "$(dirname "$0")/changes.py")" || {
    echo "::warning::Could not check the changed files, so the build runs." >&2
    run=true
  }
fi
[ "$run" = false ] || run=true
echo "run=$run" >> "$GITHUB_OUTPUT"
echo "Build needed: $run"
