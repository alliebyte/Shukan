#!/bin/bash
# Archives and signs the app and uploads it to TestFlight. A rehearsal signs and exports the IPA
# with the same certificate and profile but uploads nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
. .circleci/version.sh

: "${APPLE_DISTRIBUTION_P12:?Missing Apple distribution certificate}"
: "${APPLE_DISTRIBUTION_P12_PASSWORD:?Missing Apple distribution certificate password}"
: "${APPLE_APP_STORE_PROFILE:?Missing App Store provisioning profile}"
: "${APP_STORE_CONNECT_PRIVATE_KEY_BASE64:?Missing App Store Connect API private key}"
: "${APP_STORE_CONNECT_KEY_ID:?Missing App Store Connect API key ID}"
: "${APP_STORE_CONNECT_ISSUER_ID:?Missing App Store Connect API issuer ID}"
: "${ASC_APP_ID:?Missing App Store Connect app ID}"
: "${ASC_TESTFLIGHT_GROUP_IDS:?Missing TestFlight group IDs}"

umask 077
secrets="$(mktemp -d)"
trap 'rm -rf "$secrets"' EXIT
key="$secrets/AuthKey.p8"
printf '%s' "$APP_STORE_CONNECT_PRIVATE_KEY_BASE64" | base64 --decode > "$key"
printf '%s' "$APPLE_DISTRIBUTION_P12" | base64 --decode > "$secrets/distribution.p12"
printf '%s' "$APPLE_APP_STORE_PROFILE" | base64 --decode > "$secrets/app-store.mobileprovision"

# The beta train stays fixed. The build number counts above every build Apple knows on it.
marketing_version=0.1.4
build="$(ASC_KEY="$(cat "$key")" ASC_KEY_ID="$APP_STORE_CONNECT_KEY_ID" \
  ASC_ISSUER_ID="$APP_STORE_CONNECT_ISSUER_ID" MARKETING_VERSION="$marketing_version" \
  node .github/scripts/assign-testflight-groups.mjs --next-build)"
printf 'MARKETING_VERSION=%s\nBUILD_NUMBER=%s\n' "$marketing_version" "$build" > build/testflight.env
echo "Building $marketing_version ($build)."

keychain="$secrets/testflight.keychain-db"
keychain_password="$(openssl rand -hex 32)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$secrets/distribution.p12" -k "$keychain" -P "$APPLE_DISTRIBUTION_P12_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain"
security cms -D -i "$secrets/app-store.mobileprovision" > "$secrets/profile.plist"
uuid="$(/usr/libexec/PlistBuddy -c 'Print :UUID' "$secrets/profile.plist")"
team="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$secrets/profile.plist")"
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
cp "$secrets/app-store.mobileprovision" "$profiles/$uuid.mobileprovision"

archive="$PWD/build/testflight/Shukan.xcarchive"
xcodebuild archive -project app/Shukan.xcodeproj -scheme Shukan -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" \
  CODE_SIGN_STYLE=Manual 'CODE_SIGN_IDENTITY=Apple Distribution' \
  "PROVISIONING_PROFILE_SPECIFIER=$uuid" "DEVELOPMENT_TEAM=$team" \
  "MARKETING_VERSION=$marketing_version" "SHUKAN_VERSION=$VERSION" "CURRENT_PROJECT_VERSION=$build"
tools/check-exported-symbols.sh "$archive/Products/Applications/Shukan.app/Shukan"
tools/check-bundled-extensions.sh "$archive/Products/Applications/Shukan.app"

options="$secrets/ExportOptions.plist"
cp app/ExportOptions-upload.plist "$options"
/usr/libexec/PlistBuddy \
  -c 'Set :signingStyle manual' \
  -c 'Add :signingCertificate string Apple Distribution' \
  -c 'Add :manageAppVersionAndBuildNumber bool false' \
  -c "Add :teamID string $team" \
  -c 'Add :provisioningProfiles dict' \
  -c "Add :provisioningProfiles:com.shukanreader.app string $uuid" "$options"
if [ -z "$TAG" ]; then /usr/libexec/PlistBuddy -c 'Set :destination export' "$options"; fi
xcodebuild -exportArchive -archivePath "$archive" -exportPath build/testflight/export \
  -exportOptionsPlist "$options" -allowProvisioningUpdates -authenticationKeyPath "$key" \
  -authenticationKeyID "$APP_STORE_CONNECT_KEY_ID" -authenticationKeyIssuerID "$APP_STORE_CONNECT_ISSUER_ID"
if [ -z "$TAG" ]; then echo "Rehearsal finished: signed and exported, nothing uploaded."; fi
