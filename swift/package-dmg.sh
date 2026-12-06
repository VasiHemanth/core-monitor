#!/bin/bash
# Builds the app and wraps it in build/CoreMonitor.dmg: the app plus a link to
# /Applications, so people install it by dragging one onto the other.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
STAGE=build/dmg
DMG=build/CoreMonitor.dmg
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "build/Core Monitor.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Core Monitor" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"
echo "Built $DMG ($(du -h "$DMG" | cut -f1))"
