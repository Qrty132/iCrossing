#!/bin/bash
# Package the iOS 3.1.3 armv7 build into a fakesigned .ipa for jailbroken devices.
# Isolated from package.sh (iOS 5): uses pc/build-ios3 and patches the staged Info.plist only.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PC_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$PC_DIR/build-ios3"
BIN="$BUILD_DIR/bin/AnimalCrossing"
APP="$BUILD_DIR/AnimalCrossing.app"
IPA="$BUILD_DIR/AnimalCrossing-ios3.ipa"
ENTITLEMENTS="$BUILD_DIR/entitlements-ios3.plist"
BUNDLE_ID="com.epic994.icrossing"
PLISTBUDDY="/usr/libexec/PlistBuddy"

if [ ! -f "$BIN" ]; then
    echo "error: missing binary $BIN (build it first)" >&2
    exit 1
fi
if ! command -v ldid >/dev/null 2>&1; then
    echo "error: ldid not found in PATH" >&2
    exit 1
fi
if [ ! -x "$PLISTBUDDY" ]; then
    echo "error: PlistBuddy not found at $PLISTBUDDY" >&2
    exit 1
fi

rm -rf "$APP" "$BUILD_DIR/Payload" "$IPA" "$ENTITLEMENTS"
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

# Patch the staged Info.plist for iOS 3.1.3 (the source Info.plist is left untouched).
plist_set() { # plist_set <plist> <key-path> <type> <value>
    "$PLISTBUDDY" -c "Set :$2 $4" "$1" 2>/dev/null \
        || "$PLISTBUDDY" -c "Add :$2 $3 $4" "$1"
}
INFO="$APP/Info.plist"
plist_set "$INFO" CFBundleIdentifier string "$BUNDLE_ID"
# iOS 3.x reads CFBundleIconFile directly (CFBundleIconFiles is iOS 3.2+/5+).
plist_set "$INFO" CFBundleIconFile string "Icon.png"
plist_set "$INFO" MinimumOSVersion string "3.1.3"
"$PLISTBUDDY" -c "Delete :UIDeviceFamily" "$INFO" 2>/dev/null || true
"$PLISTBUDDY" -c "Add :UIDeviceFamily array" "$INFO"
"$PLISTBUDDY" -c "Add :UIDeviceFamily:0 integer 1" "$INFO"

# Entitlements for fakesigning.
"$PLISTBUDDY" -c "Add :application-identifier string $BUNDLE_ID" "$ENTITLEMENTS"

chmod 755 "$APP/AnimalCrossing"
ldid -S"$ENTITLEMENTS" "$APP/AnimalCrossing"

mkdir -p "$BUILD_DIR/Payload"
cp -R "$APP" "$BUILD_DIR/Payload/AnimalCrossing.app"
(cd "$BUILD_DIR" && zip -qry "$IPA" Payload)
rm -rf "$BUILD_DIR/Payload"

echo "Created $IPA"
