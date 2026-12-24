#!/bin/sh
# Build Velo: ./build.sh  ->  build/Velo.app
set -e
cd "$(dirname "$0")"
APP=build/Velo.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
echo "Building Velo (about a minute) ..."
swiftc -O -suppress-warnings -swift-version 5 -o "$APP/Contents/MacOS/Velo" Sources/*.swift \
  -framework AppKit -framework Speech -framework AVFoundation -framework Carbon -framework ApplicationServices -framework WebKit -framework CoreML
cp Info.plist "$APP/Contents/Info.plist"
# Sign with a stable development certificate so macOS keeps the permissions (Screen Recording, Accessibility) across rebuilds.
# Without one, fall back to ad-hoc signing (permissions must be re-granted after each build).
ID=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')
if [ -n "$ID" ] && codesign --force --sign "$ID" "$APP" >/dev/null 2>&1; then :; else codesign --force --sign - "$APP" >/dev/null 2>&1 || true; fi
echo "Built: $APP"
