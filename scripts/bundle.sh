#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

EMBED_MODEL=0
for arg in "$@"; do
    case "$arg" in
        --embed-model) EMBED_MODEL=1 ;;
    esac
done

if [[ ! -f "Vendor/onnxruntime/lib/libonnxruntime.1.dylib" ]]; then
    ./scripts/setup.sh
fi

if [[ ! -f "Resources/Schwa.icns" ]]; then
    swift scripts/make-icon.swift
fi

echo "==> Building Schwa (release)..."
swift build -c release --product Schwa

BIN_DIR="$(swift build -c release --show-bin-path)"
APP_DIR="${SCHWA_APP_OUT:-$ROOT/build/Schwa.app}"

rm -rf "$APP_DIR"
mkdir -p \
    "$APP_DIR/Contents/MacOS" \
    "$APP_DIR/Contents/Frameworks" \
    "$APP_DIR/Contents/Resources"

cp "$BIN_DIR/Schwa" "$APP_DIR/Contents/MacOS/Schwa"
cp "$ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ROOT/Resources/Schwa.icns" "$APP_DIR/Contents/Resources/Schwa.icns"
cp -L "$ROOT/Vendor/onnxruntime/lib/libonnxruntime.1.dylib" "$APP_DIR/Contents/Frameworks/libonnxruntime.1.dylib"

if [[ "$EMBED_MODEL" -eq 1 ]]; then
    if [[ ! -f "Models/phoneticxeus-onnx/model.int8.onnx" ]]; then
        ./scripts/setup.sh
    fi
    mkdir -p "$APP_DIR/Contents/Resources/Models/phoneticxeus-onnx"
    cp "$ROOT/Models/phoneticxeus-onnx/model.int8.onnx" \
       "$APP_DIR/Contents/Resources/Models/phoneticxeus-onnx/"
    cp "$ROOT/Models/phoneticxeus-onnx/ipa_vocab.json" \
       "$APP_DIR/Contents/Resources/Models/phoneticxeus-onnx/"
fi

IDENTITY="${SCHWA_SIGNING_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' \
        | head -n 1 || true)"
fi

ENTITLEMENTS="$ROOT/Resources/Schwa.entitlements"
if [[ -n "$IDENTITY" ]]; then
    echo "==> Signing with ${IDENTITY} (hardened runtime)..."
    codesign --force --options runtime --timestamp --sign "$IDENTITY" \
        "$APP_DIR/Contents/Frameworks/libonnxruntime.1.dylib"
    codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" \
        --sign "$IDENTITY" "$APP_DIR"
else
    echo "==> No Developer ID identity found; ad-hoc signing..."
    codesign --force --sign - "$APP_DIR/Contents/Frameworks/libonnxruntime.1.dylib"
    codesign --force --entitlements "$ENTITLEMENTS" --sign - "$APP_DIR"
fi

codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "==> Bundled: $APP_DIR"
du -sh "$APP_DIR"
