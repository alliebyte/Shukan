#!/usr/bin/env bash
# Checks that a built or archived Shukan.app carries every bundled extension file pinned in
# app/BundledExtensions.lock, with the pinned SHA-256, plus the seed that installs them.
#
#   tools/check-bundled-extensions.sh path/to/Shukan.app
set -euo pipefail
app="${1:?usage: $0 path/to/Shukan.app}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -f "$app/BundledSeed.json" ] || { echo "error: $app has no BundledSeed.json" >&2; exit 1; }
count=0
while read -r kind path sum; do
  [ "$kind" = "file" ] || continue
  file="$app/BundledExtensions/$path"
  [ -f "$file" ] || { echo "error: $app is missing BundledExtensions/$path" >&2; exit 1; }
  actual="$(shasum -a 256 "$file" | cut -d' ' -f1)"
  [ "$actual" = "$sum" ] || { echo "error: BundledExtensions/$path has SHA-256 $actual, expected $sum" >&2; exit 1; }
  count=$((count + 1))
done < "$root/app/BundledExtensions.lock"
echo "bundled extensions: $count pinned files present with matching SHA-256"
