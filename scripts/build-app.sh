#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="$ROOT/dist"
APP_BUNDLE="$DIST/PocketLog.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "1/4 Building PocketLog (release)..."
cd "$ROOT"
# Prefer MacOSX26.5.sdk on Command Line Tools installs where macOS 27's SwiftUIMacros plugin isn't bundled.
if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ] && [ -z "${SDKROOT:-}" ]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi
swift build -c release -Xlinker -dead_strip

if [ -f "$ROOT/Resources/icon-source.jpg" ] && [ -f "$ROOT/scripts/generate-icon.swift" ]; then
    echo "2/4 Generating AppIcon.icns..."
    ICON_TMP="$DIST/.icon-build"
    mkdir -p "$ICON_TMP"
    swift "$ROOT/scripts/generate-icon.swift" "$ICON_TMP" "$ROOT/Resources/icon-source.jpg" "$ROOT/Resources"
    iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o "$ROOT/Resources/AppIcon.icns"
    rm -rf "$ICON_TMP"
else
    echo "2/4 Using existing AppIcon assets..."
fi

echo "3/4 Assembling PocketLog.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$ROOT/.build/release/PocketLog" "$MACOS_DIR/PocketLog"
chmod +x "$MACOS_DIR/PocketLog"
# Strip local and non-essential symbols to reduce reverse-engineering metadata
strip -x "$MACOS_DIR/PocketLog"
cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
cp "$ROOT/Resources/AppIcon-Light.png" "$RESOURCES_DIR/AppIcon-Light.png"
cp "$ROOT/Resources/AppIcon-Dark.png" "$RESOURCES_DIR/AppIcon-Dark.png"
cp "$ROOT/Resources/AppIcon-Glyph.png" "$RESOURCES_DIR/AppIcon-Glyph.png"
if [ -d "$ROOT/Resources/LUTs" ]; then
    mkdir -p "$RESOURCES_DIR/LUTs"
    for cube in "$ROOT/Resources/LUTs/"*.cube; do
        [ -f "$cube" ] || continue
        base="$(basename "$cube" .cube)"
        swift "$ROOT/scripts/pack-lut.swift" "$cube" "$RESOURCES_DIR/LUTs/${base}.plut"
    done
fi
if [ -d "$ROOT/Resources/bin" ]; then
    mkdir -p "$RESOURCES_DIR/bin"
    cp -R "$ROOT/Resources/bin/." "$RESOURCES_DIR/bin/"
    chmod +x "$RESOURCES_DIR/bin/ffmpeg" "$RESOURCES_DIR/bin/ffprobe" 2>/dev/null || true
    chmod +x "$RESOURCES_DIR/bin/exiftool" 2>/dev/null || true
fi

echo "4/4 Ad-hoc code signing PocketLog.app..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Done: $APP_BUNDLE"
