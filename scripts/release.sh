#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

INFO_PLIST="$ROOT/Resources/Info.plist"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")"
DIST_DIR="$ROOT/dist"
APP_BUNDLE="$DIST_DIR/Schwa.app"
DMG_NAME="Schwa-${VERSION}-macOS-arm64.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"

SIGN_IDENTITY="${SCHWA_SIGNING_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' \
    | head -n 1 || true)}"

if [[ -z "$SIGN_IDENTITY" ]]; then
    echo "Error: A 'Developer ID Application' signing identity is required for release builds." >&2
    exit 1
fi

NOTARY_ARGS=()
if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
    NOTARY_ARGS=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
    NOTARY_ARGS=(--apple-id "$APPLE_ID" --password "$APPLE_APP_PASSWORD" --team-id "$APPLE_TEAM_ID")
fi

notarize_artifact() {
    local artifact="$1"
    echo "==> Submitting $(basename "$artifact") to Apple notarization service..."
    local submission
    submission="$(xcrun notarytool submit "$artifact" "${NOTARY_ARGS[@]}" --wait --output-format json)"
    local sub_id sub_status
    sub_id="$(plutil -extract id raw - <<<"$submission")"
    sub_status="$(plutil -extract status raw - <<<"$submission")"
    if [[ "$sub_status" != "Accepted" ]]; then
        echo "Notarization ${sub_id} failed with status: ${sub_status}" >&2
        xcrun notarytool log "$sub_id" "${NOTARY_ARGS[@]}" >&2 || true
        exit 1
    fi
    echo "==> Notarization ${sub_id} accepted."
}

mkdir -p "$DIST_DIR"
SCHWA_APP_OUT="$APP_BUNDLE" SCHWA_SIGNING_IDENTITY="$SIGN_IDENTITY" ./scripts/bundle.sh

if [[ ${#NOTARY_ARGS[@]} -gt 0 ]]; then
    TMP_ZIP_DIR="$(mktemp -d)"
    APP_ZIP="$TMP_ZIP_DIR/Schwa.zip"
    ditto -c -k --keepParent "$APP_BUNDLE" "$APP_ZIP"
    notarize_artifact "$APP_ZIP"
    rm -rf "$TMP_ZIP_DIR"

    echo "==> Stapling notarization ticket to Schwa.app..."
    xcrun stapler staple "$APP_BUNDLE"
    xcrun stapler validate "$APP_BUNDLE"
    spctl --assess --type execute --verbose=4 "$APP_BUNDLE"
fi

echo "==> Building DMG: $DMG_PATH"
DMG_STAGE="$(mktemp -d)"
cp -R "$APP_BUNDLE" "$DMG_STAGE/Schwa.app"
ln -s /Applications "$DMG_STAGE/Applications"
rm -f "$DMG_PATH" "${DMG_PATH}.sha256"
hdiutil create -volname "Schwa" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH"
rm -rf "$DMG_STAGE"

echo "==> Signing DMG..."
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
codesign --verify --verbose=2 "$DMG_PATH"

if [[ ${#NOTARY_ARGS[@]} -gt 0 ]]; then
    notarize_artifact "$DMG_PATH"
    echo "==> Stapling notarization ticket to DMG..."
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"
else
    echo "NOTE: Signed with Developer ID but NOT notarized (set NOTARY_KEYCHAIN_PROFILE or APPLE_ID + APPLE_APP_PASSWORD + APPLE_TEAM_ID)."
fi

(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")
echo "==> Release ready:"
ls -lh "$DMG_PATH" "${DMG_PATH}.sha256"
