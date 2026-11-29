#!/usr/bin/env bash
# Packages the Mac Catalyst .xcarchive into a distributable .app zip and .dmg, ad-hoc signed.
# No Apple Developer account needed. Because the app is neither Developer ID signed nor
# notarized, macOS Gatekeeper blocks the first launch: see docs/MAC.md (right-click > Open, or
# `xattr -cr SL_Proxy.app`).
#
#   ARCHIVE_PATH  default build/SL_Proxy_Mac.xcarchive
#   OUT_DIR       default build/mac
#   OUT_BASENAME  default SailorsLoot-Mac
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCHIVE_PATH="${ARCHIVE_PATH:-build/SL_Proxy_Mac.xcarchive}"
OUT_DIR="${OUT_DIR:-build/mac}"
OUT_BASENAME="${OUT_BASENAME:-SailorsLoot-Mac}"
APP_NAME="${APP_NAME:-SL_Proxy}"
ENTITLEMENTS="${ENTITLEMENTS:-$ROOT/SL_ProxyMac/SL_Proxy-Mac.entitlements}"

SRC_APP="$ARCHIVE_PATH/Products/Applications/$APP_NAME.app"
[ -d "$SRC_APP" ] || { echo "App bundle not found at $SRC_APP"; exit 1; }

rm -rf "$OUT_DIR"; mkdir -p "$OUT_DIR/stage"
APP="$OUT_DIR/stage/$APP_NAME.app"
ditto "$SRC_APP" "$APP"

echo "Bundle layout:"; ls -1 "$APP/Contents" | sed 's/^/  /'
BIN="$APP/Contents/MacOS/$APP_NAME"
[ -x "$BIN" ] || { echo "Executable missing at $BIN"; exit 1; }
echo "Architectures: $(lipo -archs "$BIN")"

# Embedded frameworks are signed first (inside out), then the app. gomobile frameworks have
# been seen without an Info.plist, which makes codesign reject the bundle: report it clearly.
for fw in "$APP"/Contents/Frameworks/*.framework; do
  [ -d "$fw" ] || continue
  if [ ! -f "$fw/Resources/Info.plist" ] && [ ! -f "$fw/Versions/A/Resources/Info.plist" ] && [ ! -f "$fw/Info.plist" ]; then
    echo "warning: $(basename "$fw") has no Info.plist; codesign may refuse it"
  fi
  echo "Signing $(basename "$fw") (ad-hoc)"
  codesign --force --sign - --timestamp=none "$fw"
done
echo "Signing $APP_NAME.app (ad-hoc)"
codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT_DIR/$OUT_BASENAME.zip"

ln -s /Applications "$OUT_DIR/stage/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$OUT_DIR/stage" -ov -format UDZO "$OUT_DIR/$OUT_BASENAME.dmg" >/dev/null
rm -rf "$OUT_DIR/stage"

echo "Produced:"; ls -lh "$OUT_DIR"
