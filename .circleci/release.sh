#!/bin/bash
# Builds an unsigned IPA for sideloading (AltStore, SideStore, Feather and similar tools re-sign it
# on the device) and publishes it on a GitHub release with source.json, the repository file those
# tools read to offer updates.
#
# The release is built as a draft and published last, so a half-finished run is never visible and
# can be run again. A published release is never changed.
set -euo pipefail
cd "$(dirname "$0")/.."
. .circleci/version.sh

export GH_REPO=alliebyte/Shukan
: "${GH_TOKEN:?Missing GitHub token}"
work="$PWD/build/release"
rm -rf "$work"
mkdir -p "$work/source" "$work/ipa/Payload"

if [ -n "$TAG" ] && [ "$(gh release view "$TAG" --json isDraft --jq .isDraft 2>/dev/null || true)" = false ]; then
  echo "error: $TAG is already published. Publish a new version tag instead." >&2
  exit 1
fi

# The feed comes from the highest published version that has one, so an interrupted or older release
# cannot reset the history. No such release starts a new feed; any API failure stops the run.
tags="$(gh api --paginate "repos/$GH_REPO/releases?per_page=100" \
  --jq '.[] | select(.draft == false and any(.assets[]; .name == "source.json")) | .tag_name')"
prior="$(printf '%s\n' "$tags" | sed -n 's/^v//p' | grep -E '^[0-9]+\.[0-9]+(\.[0-9]+)?$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1 || true)"
feed="$work/source/source.json"
if [ -n "$prior" ]; then
  gh release download "v$prior" --pattern source.json --dir "$work/source"
  [ -s "$feed" ] || { echo "error: v$prior's source.json is empty; stopping so the feed is not reset." >&2; exit 1; }
  echo "Starting from v$prior's source.json."
else
  cat > "$feed" <<'JSON'
{
  "name": "Shūkan",
  "identifier": "com.shukanreader.app.source",
  "subtitle": "Source for the Shūkan iOS manga reader",
  "website": "https://github.com/alliebyte/Shukan",
  "iconURL": "https://raw.githubusercontent.com/alliebyte/Shukan/main/.github/assets/icon.png",
  "tintColor": "C8202F",
  "apps": [
    {
      "name": "Shūkan",
      "bundleIdentifier": "com.shukanreader.app",
      "developerName": "Shūkan contributors",
      "subtitle": "A native manga reader that runs Mihon extensions",
      "iconURL": "https://raw.githubusercontent.com/alliebyte/Shukan/main/.github/assets/icon.png",
      "versions": []
    }
  ],
  "news": []
}
JSON
  echo "No published release has a source.json; starting a new one."
fi

# No signing identity: the sideloading tool signs the app on the device.
xcodebuild archive -project app/Shukan.xcodeproj -scheme Shukan -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work/Shukan.xcarchive" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
  "MARKETING_VERSION=$VERSION" "SHUKAN_VERSION=$VERSION" CURRENT_PROJECT_VERSION=1
app="$work/Shukan.xcarchive/Products/Applications/Shukan.app"
tools/check-exported-symbols.sh "$app/Shukan"
tools/check-bundled-extensions.sh "$app"
ipa="$work/Shukan-$VERSION.ipa"
cp -R "$app" "$work/ipa/Payload/"
ditto -c -k --sequesterRsrc --keepParent "$work/ipa/Payload" "$ipa"

notes="$work/notes.md"
if [ -n "$TAG" ]; then
  if gh release view "$TAG" > /dev/null 2>&1; then
    echo "Draft $TAG exists; keeping its notes."
  else
    gh release create "$TAG" --draft --verify-tag --title "Shūkan $VERSION" --generate-notes
  fi
  gh release upload "$TAG" "$ipa" --clobber
  gh release view "$TAG" --json body --jq .body > "$notes"
else
  : > "$notes"
fi

# Best effort: any failure keeps the generated notes that are already on the release.
if git fetch --quiet --force --tags origin && VERSION="$VERSION" .circleci/draft-notes.sh "${TAG:-HEAD}" "$notes" > "$work/notes-new.md" \
  && { [ -z "$TAG" ] || gh release edit "$TAG" --notes-file "$work/notes-new.md"; }; then
  mv "$work/notes-new.md" "$notes"
else
  echo "Keeping the generated notes."
fi

# The feed follows the newest version only. An older version ships its IPA and is published without
# becoming the latest release, which the canonical source URL reads.
top="$(jq -r '.apps[0].versions[0].version // "0"' "$feed")"
newest=true
if [ "$(printf '%s\n%s\n' "$VERSION" "$top" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" != "$VERSION" ]; then
  newest=false
  echo "$VERSION is older than the feed's newest version ($top); the feed is not changed."
else
  jq --arg version "$VERSION" \
    --arg build "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist")" \
    --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg url "https://github.com/$GH_REPO/releases/download/v$VERSION/Shukan-$VERSION.ipa" \
    --arg notes "$(sed '1{/^<!-- opencode-summary -->$/d;}' "$notes")" \
    --argjson size "$(stat -f%z "$ipa")" '
      {version: $version, buildVersion: $build, date: $date, localizedDescription: $notes,
        downloadURL: $url, size: $size, minOSVersion: "26.0"} as $entry
      | .apps[0].versions = ([$entry] + ((.apps[0].versions // []) | map(select(.version != $version)))
        | sort_by(.version | split(".") | map(tonumber)) | reverse)
      | .apps[0] += (.apps[0].versions[0]
        | {version, versionDate: .date, downloadURL, localizedDescription, size, minOSVersion})
    ' "$feed" > "$work/source-new.json"
  mv "$work/source-new.json" "$feed"
fi

if [ -z "$TAG" ]; then
  echo "Rehearsal finished. Notes:"
  cat "$notes"
  echo "Newest feed entry:"
  jq '.apps[0].versions[0] | del(.localizedDescription)' "$feed"
  exit 0
fi
if [ "$newest" = true ]; then gh release upload "$TAG" "$feed" --clobber; fi
gh release edit "$TAG" --draft=false --latest="$newest"
