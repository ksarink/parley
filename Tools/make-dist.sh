#!/bin/bash
# Builds a Release Parley.app into dist/, ready to drag into /Applications, plus
# dist/Parley-<version>.zip of it to pass around (also what the release workflow publishes).
#
# VERSION=1.2.0 BUILD_NUMBER=42 override project.yml's MARKETING_VERSION / CURRENT_PROJECT_VERSION.
#
# Signing: with the "Parley Release Signing" certificate (self-signed, see README) when it is
# in a keychain, otherwise ad hoc. The fixed certificate keeps granted permissions (microphone,
# Accessibility) across updates; ad hoc, macOS sees every build as a new app.
# SIGNING_IDENTITY (name or SHA-1) and SIGNING_KEYCHAIN choose it explicitly (the release workflow).
# Until there is a Developer ID (PLAN.md, M6) Gatekeeper blocks a downloaded copy's first
# launch either way (System Settings › Privacy & Security › Open Anyway); the Homebrew cask
# avoids that.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHS="${ARCHS:-arm64}"   # Apple Silicon; ARCHS="arm64 x86_64" for a universal build
BUILD_DIR="build/dist"
OUT_DIR="dist"

xcodegen generate --quiet
VERSION_SETTINGS=()
[[ -n "${VERSION:-}" ]] && VERSION_SETTINGS+=("MARKETING_VERSION=$VERSION")
[[ -n "${BUILD_NUMBER:-}" ]] && VERSION_SETTINGS+=("CURRENT_PROJECT_VERSION=$BUILD_NUMBER")
rm -rf "$BUILD_DIR/Build/Products/Release/Parley.app"
xcodebuild -project Parley.xcodeproj -scheme Parley -configuration Release \
    -derivedDataPath "$BUILD_DIR" -onlyUsePackageVersionsFromResolvedFile ARCHS="$ARCHS" ONLY_ACTIVE_ARCH=NO ${VERSION_SETTINGS[@]+"${VERSION_SETTINGS[@]}"} build \
    | grep -E "error:|\*\* BUILD" || true

APP="$BUILD_DIR/Build/Products/Release/Parley.app"
[[ -d "$APP" ]] || { echo "Build failed: no $APP" >&2; exit 1; }

SIGNING_NAME="Parley Release Signing"
KEYCHAIN_ARGS=()
[[ -n "${SIGNING_KEYCHAIN:-}" ]] && KEYCHAIN_ARGS=(--keychain "$SIGNING_KEYCHAIN")
if [[ -z "${SIGNING_IDENTITY:-}" ]]; then
    # Self-signed, so not "valid" to macOS: look without -v.
    SIGNING_IDENTITY=$(security find-identity -p codesigning ${SIGNING_KEYCHAIN:+"$SIGNING_KEYCHAIN"} \
        | awk -v name="\"$SIGNING_NAME\"" 'index($0, name) { print $2; exit }')
fi
if [[ -n "$SIGNING_IDENTITY" ]]; then
    # Same entitlements, hardened runtime and identifier; only the signer changes.
    codesign --force --sign "$SIGNING_IDENTITY" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --timestamp=none \
        --preserve-metadata=identifier,entitlements,flags,runtime "$APP"
    SIGNED_WITH="$SIGNING_NAME ($SIGNING_IDENTITY)"
else
    echo "warning: \"$SIGNING_NAME\" not found: signed ad hoc" >&2
    SIGNED_WITH="ad hoc"
fi
codesign --verify --deep --strict "$APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q audio-input \
    || { echo "Signed app lost its microphone entitlement" >&2; exit 1; }

mkdir -p "$OUT_DIR"
rm -rf "$OUT_DIR/Parley.app"
ditto "$APP" "$OUT_DIR/Parley.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$OUT_DIR/Parley.app/Contents/Info.plist")
ZIP="$OUT_DIR/Parley-$VERSION.zip"
rm -f "$ZIP"
# ditto keeps the signature, symlinks and extended attributes intact (unlike plain zip).
ditto -c -k --keepParent "$OUT_DIR/Parley.app" "$ZIP"
echo "Parley $VERSION ($ARCHS), signed $SIGNED_WITH:"
echo "  $(pwd)/$OUT_DIR/Parley.app ($(du -sh "$OUT_DIR/Parley.app" | cut -f1))"
echo "  $(pwd)/$ZIP ($(du -h "$ZIP" | cut -f1))"
