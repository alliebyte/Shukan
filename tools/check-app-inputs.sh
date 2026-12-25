#!/usr/bin/env bash
# Xcode build phase of the Shukan target (also runnable by hand from the repository root).
#
# 1. Refuses to build with staged host jars older than the host sources. The app bundles
#    build/ios-runtime/host as it is; a stale copy lacks bridge methods the app calls
#    (for example source.preferences), so features fail only at run time. The same goes for the class
#    cache made from them (runtime/56-class-cache.sh).
# 2. Verifies the pinned bundled extension files (app/BundledExtensions.lock) and copies them
#    into the app as BundledExtensions/. Release builds fail if any is missing; Debug builds
#    warn and build without them (no extension is then preinstalled).
# 3. Writes the branch being built (or the tag, or the commit) into the app as Branch.txt, for Settings.
#    The build phase lists that file as its output, or Xcode would not sign the app again after it changes.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
configuration="${CONFIGURATION:-Release}"

fail() { echo "error: $*" >&2; exit 1; }

# 1. Host jars
stamp_file="$root/build/ios-runtime/host-source.stamp"
[ -f "$stamp_file" ] || fail "The staged host has no source stamp. Run runtime/55-stage-host.sh."
expected="$("$root/runtime/host-stamp.sh")"
[ "$(cat "$stamp_file")" = "$expected" ] \
  || fail "The staged host jars are older than host/. Run runtime/55-stage-host.sh, then build again."

# The class cache in the same folder must fit these jars, the class library and the VM.
[ -f "$root/build/ios-runtime/class-cache.stamp" ] \
  && [ "$(cat "$root/build/ios-runtime/class-cache.stamp")" = "$("$root/runtime/class-cache-stamp.sh")" ] \
  || fail "The class cache is missing or older than the runtime or the host. Run runtime/56-class-cache.sh, then build again."

# 2. Bundled extensions
lock="$root/app/BundledExtensions.lock"
seed="$root/app/Shukan/BundledSeed.json"
# Each jar the seed installs must be pinned in the lock with the same SHA-256, or first-launch
# installation fails its checksum.
count="$(plutil -extract extensions raw -o - "$seed")"
for ((i = 0; i < count; i++)); do
  jar="$(plutil -extract "extensions.$i.jar" raw -o - "$seed")"
  sum="$(plutil -extract "extensions.$i.sha256" raw -o - "$seed")"
  grep -Fqx -- "file $jar $sum" "$lock" \
    || fail "app/Shukan/BundledSeed.json installs $jar with SHA-256 $sum, which app/BundledExtensions.lock does not pin."
done
fetched="$root/build/bundled-extensions"
missing=()
while read -r kind path sum; do
  [ "$kind" = "file" ] || continue
  file="$fetched/$path"
  if [ ! -f "$file" ]; then
    missing+=("$path")
    continue
  fi
  actual="$(shasum -a 256 "$file" | cut -d' ' -f1)"
  [ "$actual" = "$sum" ] || fail "build/bundled-extensions/$path has SHA-256 $actual, expected $sum. Run runtime/60-fetch-bundled-extensions.sh."
done < "$lock"

if [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]; then
  destination="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/BundledExtensions"
else
  destination=""
fi

# 3. Branch name. Release builds check out a tag, which is on no branch.
if [ -n "$destination" ]; then
  branch="$(git -C "$root" branch --show-current 2>/dev/null || true)"
  [ -n "$branch" ] || branch="$(git -C "$root" describe --tags --exact-match 2>/dev/null || true)"
  [ -n "$branch" ] || branch="$(git -C "$root" rev-parse --short HEAD 2>/dev/null || true)"
  mkdir -p "$(dirname "$destination")"
  printf '%s' "${branch:-?}" > "$(dirname "$destination")/Branch.txt"
fi

if [ "${#missing[@]}" -gt 0 ]; then
  message="Bundled extension files are missing (${missing[*]}). Run runtime/60-fetch-bundled-extensions.sh."
  [ "$configuration" = "Release" ] && fail "$message"
  echo "warning: $message This Debug build preinstalls no extension."
  [ -n "$destination" ] && rm -rf "$destination"
  exit 0
fi

if [ -n "$destination" ]; then
  rm -rf "$destination"
  mkdir -p "$destination"
  while read -r kind path sum; do
    [ "$kind" = "file" ] || continue
    mkdir -p "$destination/$(dirname "$path")"
    cp "$fetched/$path" "$destination/$path"
  done < "$lock"
  echo "Bundled extensions copied into $destination"
else
  echo "Host stamp and bundled extension files are current."
fi
