#!/bin/bash
#
# Archives voiceliner2 from this checkout and uploads it to TestFlight, no clicks.
#
# Signing uses the Apple ID signed into Xcode (automatic signing). The upload uses an
# App Store Connect API key, because Xcode's own upload path needs an interactive
# re-sign-in whenever its App Store Connect session lapses.
#
# One-time setup (the same team key loggie uses works here):
#   ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8
#   ~/.appstoreconnect/voiceliner.env containing
#     ASC_KEY_ID=XXXXXXXXXX
#     ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
# Setting ASC_KEY_ID / ASC_ISSUER_ID in the environment takes precedence.
#
# Needs xcodegen (brew install xcodegen).
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="$HOME/.appstoreconnect/voiceliner.env"
if [[ -f "$CONFIG" ]]; then
  # Only the two ids are read; the file is not sourced.
  : "${ASC_KEY_ID:=$(sed -n 's/^ASC_KEY_ID=//p' "$CONFIG")}"
  : "${ASC_ISSUER_ID:=$(sed -n 's/^ASC_ISSUER_ID=//p' "$CONFIG")}"
fi
: "${ASC_KEY_ID:?set ASC_KEY_ID (or write $CONFIG)}"
: "${ASC_ISSUER_ID:?set ASC_ISSUER_ID (or write $CONFIG)}"

BUILD_DIR=build
ARCHIVE="$BUILD_DIR/Voiceliner.xcarchive"
EXPORT="$BUILD_DIR/export"

# Must rise with every upload. UTC date stamp, matching CI's numbering, so local and CI
# builds never collide or go backwards.
BUILD=$(date -u +%Y%m%d%H%M)
echo "==> build $BUILD ($(git rev-parse --short HEAD))"

echo "==> generate project"
(cd ios && xcodegen generate --quiet)

echo "==> archive"
rm -rf "$ARCHIVE" "$EXPORT"
xcodebuild archive \
  -project ios/Voiceliner.xcodeproj -scheme Voiceliner \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  -quiet \
  CURRENT_PROJECT_VERSION="$BUILD"

echo "==> export"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath "$EXPORT" \
  -exportOptionsPlist scripts/ExportOptions.plist \
  -allowProvisioningUpdates \
  -quiet

echo "==> upload"
xcrun altool --upload-app \
  --type ios \
  --file "$EXPORT/Voiceliner.ipa" \
  --apiKey "$ASC_KEY_ID" \
  --apiIssuer "$ASC_ISSUER_ID"

echo "==> done: build $BUILD. Processing takes a few minutes before it shows in TestFlight."
