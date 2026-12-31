#!/bin/bash
# Package the iOS 5 armv7 build into a fakesigned .ipa for jailbroken devices.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PC_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$PC_DIR/build-ios5"
BIN="$BUILD_DIR/bin/AnimalCrossing"
APP="$BUILD_DIR/AnimalCrossing.app"
IPA="$BUILD_DIR/AnimalCrossing-ios5.ipa"

if [ ! -f "$BIN" ]; then
    echo "error: missing binary $BIN (build it first)" >&2
    exit 1
fi
if ! command -v ldid >/dev/null 2>&1; then
    echo "error: ldid not found in PATH" >&2
    exit 1
fi

rm -rf "$APP" "$BUILD_DIR/Payload" "$IPA"
mkdir -p "$APP"

cp "$BIN" "$APP/AnimalCrossing"
cp "$SCRIPT_DIR/Info.plist" "$APP/Info.plist"
printf 'APPL????' > "$APP/PkgInfo"

# App icons (iPhone/iPod/iPad, standard + Retina); listed in CFBundleIconFiles.
for icon in Icon.png Icon@2x.png Icon-72.png Icon-72@2x.png \
            Icon-Small.png Icon-Small@2x.png Icon-Small-50.png Icon-Small-50@2x.png; do
    if [ ! -f "$SCRIPT_DIR/$icon" ]; then
        echo "error: missing icon $SCRIPT_DIR/$icon" >&2
        exit 1
    fi
    cp "$SCRIPT_DIR/$icon" "$APP/$icon"
done

# Optional runtime resources (only copied if present).
if [ -d "$PC_DIR/shaders" ]; then
    mkdir -p "$APP/shaders"
    cp -R "$PC_DIR/shaders/." "$APP/shaders/"
fi
if [ -d "$PC_DIR/assets" ]; then
    mkdir -p "$APP/assets"
    cp -R "$PC_DIR/assets/." "$APP/assets/"
fi

chmod 755 "$APP/AnimalCrossing"
ldid -S "$APP/AnimalCrossing"

mkdir -p "$BUILD_DIR/Payload"
cp -R "$APP" "$BUILD_DIR/Payload/AnimalCrossing.app"
(cd "$BUILD_DIR" && zip -qry "$IPA" Payload)
rm -rf "$BUILD_DIR/Payload"

echo "Created $IPA"
