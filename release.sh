#!/bin/bash
# Makes the download: build/Smolder.dmg, signed and checked by Apple.
# Needs a Developer ID certificate, and Apple credentials saved once with:
#   xcrun notarytool store-credentials smolder
set -euo pipefail
cd "$(dirname "$0")"
PROFILE=${NOTARY_PROFILE:-smolder}
APP=build/Smolder.app DMG=build/Smolder.dmg
IDENTITY=$(security find-identity -v -p codesigning | awk '/"Developer ID Application/{print $2; exit}')
[ -n "$IDENTITY" ] || { echo "No Developer ID certificate." >&2; exit 1; }

notarize() {
  local answer
  answer=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json)
  echo "$answer"
  [ "$(plutil -extract status raw - <<<"$answer")" = "Accepted" ]
}

./test.sh
./build.sh
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"

# The app carries its own approval, so it opens even offline after it's copied out of the disk image.
ditto -c -k --keepParent "$APP" build/notarize.zip
notarize build/notarize.zip
xcrun stapler staple "$APP"

rm -rf build/dmg "$DMG" build/notarize.zip && mkdir build/dmg
ditto "$APP" build/dmg/Smolder.app
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname Smolder -srcfolder build/dmg -format UDZO "$DMG"
rm -rf build/dmg
codesign --timestamp --sign "$IDENTITY" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"
echo "Ready: $DMG"
