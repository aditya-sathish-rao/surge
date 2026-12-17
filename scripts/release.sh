#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

DEFAULT_VERSION="$(
  grep -E '^MARKETING_VERSION[[:space:]]*=' Config/Base.xcconfig 2>/dev/null \
    | head -n 1 \
    | sed -E 's/^MARKETING_VERSION[[:space:]]*=[[:space:]]*//' \
    | tr -d '[:space:]' \
    || true
)"
if [[ -z "$DEFAULT_VERSION" ]]; then
  DEFAULT_VERSION="0.1.0-dev"
fi

VERSION="${1:-${VERSION:-$DEFAULT_VERSION}}"
BUILD_DIR="$ROOT_DIR/build/release"
APP_PATH="$BUILD_DIR/Build/Products/Release/Surge.app"
DMG_PATH="$ROOT_DIR/build/Surge-${VERSION}.dmg"

echo "==> Generating Xcode project"
xcodegen generate

echo "==> Building Surge (${VERSION}) in Release configuration"
xcodebuild \
  -project Surge.xcodeproj \
  -scheme Surge \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$BUILD_DIR" \
  MARKETING_VERSION="$VERSION" \
  build

if [[ ! -d "$APP_PATH" ]]; then
  echo "error: expected built app at $APP_PATH" >&2
  exit 1
fi

if [[ -n "${DEVELOPER_ID_APP:-}" ]]; then
  WIDGET_APPEX="$APP_PATH/Contents/PlugIns/SurgeWidget.appex"
  if [[ -d "$WIDGET_APPEX" ]]; then
    echo "==> Signing SurgeWidget.appex with $DEVELOPER_ID_APP"
    codesign --force --sign "$DEVELOPER_ID_APP" --options runtime --timestamp "$WIDGET_APPEX"
  fi
  echo "==> Signing Surge.app with $DEVELOPER_ID_APP"
  codesign --force --sign "$DEVELOPER_ID_APP" --options runtime --timestamp "$APP_PATH"
else
  echo "==> Skipping Developer ID signing (DEVELOPER_ID_APP not set)"
fi

STAGING_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

cp -R "$APP_PATH" "$STAGING_DIR/Surge.app"
ln -s /Applications "$STAGING_DIR/Applications"

mkdir -p "$ROOT_DIR/build"
echo "==> Creating DMG at $DMG_PATH"
hdiutil create \
  -volname Surge \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

if [[ -n "${DEVELOPER_ID_APP:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
  echo "==> Submitting DMG for notarization (profile: $NOTARY_PROFILE)"
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  echo "==> Stapling notarization ticket"
  xcrun stapler staple "$DMG_PATH"
fi

SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
echo ""
echo "Release DMG: $DMG_PATH"
echo "SHA-256:     $SHA256"
