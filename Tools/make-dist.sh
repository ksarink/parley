#!/bin/bash
# Builds a Release Parley.app into dist/, ready to drag into /Applications, plus
# dist/Parley-<version>.zip of it to pass around.
#
# Until there is a Developer ID (see PLAN.md, M6) the app is signed ad hoc. On this Mac that
# is fine; on other Macs Gatekeeper blocks the first launch (right-click › Open, or System
# Settings › Privacy & Security › Open Anyway).
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHS="${ARCHS:-arm64}"   # Apple Silicon; ARCHS="arm64 x86_64" for a universal build
BUILD_DIR="build/dist"
OUT_DIR="dist"

xcodegen generate --quiet
xcodebuild -project Parley.xcodeproj -scheme Parley -configuration Release \
    -derivedDataPath "$BUILD_DIR" ARCHS="$ARCHS" ONLY_ACTIVE_ARCH=NO build \
    | grep -E "error:|\*\* BUILD" || true

APP="$BUILD_DIR/Build/Products/Release/Parley.app"
[[ -d "$APP" ]] || { echo "Build failed: no $APP" >&2; exit 1; }
codesign --verify --deep --strict "$APP"

mkdir -p "$OUT_DIR"
rm -rf "$OUT_DIR/Parley.app"
ditto "$APP" "$OUT_DIR/Parley.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$OUT_DIR/Parley.app/Contents/Info.plist")
ZIP="$OUT_DIR/Parley-$VERSION.zip"
rm -f "$ZIP"
# ditto keeps the signature, symlinks and extended attributes intact (unlike plain zip).
ditto -c -k --keepParent "$OUT_DIR/Parley.app" "$ZIP"
echo "Parley $VERSION ($ARCHS):"
echo "  $(pwd)/$OUT_DIR/Parley.app ($(du -sh "$OUT_DIR/Parley.app" | cut -f1))"
echo "  $(pwd)/$ZIP ($(du -h "$ZIP" | cut -f1))"
