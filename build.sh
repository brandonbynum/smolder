#!/bin/bash
# Builds Smolder.app for Apple silicon and Intel.
#   ./build.sh            build/Smolder.app
#   ./build.sh install    also installs it to /Applications and opens it
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Smolder.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/arch
for arch in arm64 x86_64; do
  swiftc -O -parse-as-library -swift-version 5 -target "$arch-apple-macos14.0" \
    Sources/*.swift -o "build/arch/Smolder-$arch"
done
lipo -create build/arch/Smolder-* -output "$APP/Contents/MacOS/Smolder"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

# A stable signature keeps Full Disk Access across updates. Ad hoc signatures change with every build.
# Developer ID comes first, so a build and the download count as the same app.
IDENTITIES=$(security find-identity -v -p codesigning)
IDENTITY=$(awk '/"Developer ID Application/{print $2; exit}' <<<"$IDENTITIES")
[ -n "$IDENTITY" ] || IDENTITY=$(awk '/"Apple Development/{print $2; exit}' <<<"$IDENTITIES")
[ -n "$IDENTITY" ] || echo "No Apple certificate: signing ad hoc, so macOS will forget Full Disk Access." >&2
codesign --force --options runtime --sign "${IDENTITY:--}" "$APP"

if [ "${1:-}" = "install" ]; then
  pkill -xU "$UID" Smolder 2>/dev/null || true
  # macOS refuses to open the new copy while the old one is still quitting.
  for _ in {1..50}; do pgrep -xU "$UID" Smolder >/dev/null || break; sleep 0.1; done
  sleep 0.5
  # Accounts that can't change /Applications get their own folder instead.
  DEST=/Applications
  [ -w "$DEST" ] || { DEST=~/Applications; mkdir -p "$DEST"; }
  rm -rf "$DEST/Smolder.app"
  cp -R "$APP" "$DEST/"
  # Earlier versions installed to ~/Applications. Don't leave a second copy there.
  [ "$DEST" = ~/Applications ] || rm -rf ~/Applications/Smolder.app
  open "$DEST/Smolder.app"
  echo "Installed to $DEST/Smolder.app"
fi
