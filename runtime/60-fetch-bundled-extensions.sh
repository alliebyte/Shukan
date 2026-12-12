#!/usr/bin/env bash
# Download the extension files the app bundles (app/BundledExtensions.lock) into
# build/bundled-extensions/, checking each against its pinned SHA-256. Files already present
# with the right checksum are kept, so the step works offline once it has run.
. "$(dirname "$0")/env.sh"

LOCK="$ROOT_DIR/app/BundledExtensions.lock"
OUT="$BUILD_DIR/bundled-extensions"
mkdir -p "$OUT"

source_url="$(awk '$1 == "source" { print $2 }' "$LOCK")"
[ -n "$source_url" ] || { echo "error: no source line in $LOCK" >&2; exit 1; }

count=0
while read -r kind path sum; do
  [ "$kind" = "file" ] || continue
  target="$OUT/$path"
  if [ -f "$target" ] && [ "$(shasum -a 256 "$target" | cut -d' ' -f1)" = "$sum" ]; then
    count=$((count + 1))
    continue
  fi
  mkdir -p "$(dirname "$target")"
  curl -fsSL --retry 3 -o "$target.part" "$source_url/$path"
  actual="$(shasum -a 256 "$target.part" | cut -d' ' -f1)"
  if [ "$actual" != "$sum" ]; then
    rm -f "$target.part"
    echo "error: $path has SHA-256 $actual, expected $sum" >&2
    exit 1
  fi
  mv "$target.part" "$target"
  count=$((count + 1))
done < "$LOCK"
echo "bundled extensions: $count files verified in $OUT"
