#!/bin/bash
# Build a universal app using only Apple's command line tools.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022

mkdir -p build
work="$(mktemp -d "$PWD/build/compile.XXXXXX")"
trap 'rm -rf "$work"' EXIT
bundle="$work/LunchPad.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"

plutil -lint Resources/Info.plist
minimum="$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)"
cp -X Resources/Info.plist "$bundle/Contents/Info.plist"
./Scripts/icon.sh
cp -X build/AppIcon.icns "$bundle/Contents/Resources/AppIcon.icns"
cp -X LICENSE "$bundle/Contents/Resources/LICENSE"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
for arch in arm64 x86_64; do
    echo "Compiling LunchPad for $arch"
    xcrun swiftc -sdk "$sdk" -target "$arch-apple-macosx$minimum" \
        -swift-version 5 -parse-as-library -module-name LunchPad \
        -O -whole-module-optimization Sources/*.swift -o "$work/$arch"
done
binary="$bundle/Contents/MacOS/LunchPad"
xcrun lipo -create "$work/arm64" "$work/x86_64" -output "$binary"
xcrun lipo "$binary" -verify_arch arm64 x86_64

if [[ -n "${APP_SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$APP_SIGN_IDENTITY" --timestamp --options runtime "$bundle"
else
    codesign --force --sign - --timestamp=none --options runtime "$bundle"
fi
codesign --verify --strict --all-architectures --verbose=2 "$bundle"

# Publish only after both builds and the signature check succeeded.
if [[ -e build/LunchPad.app || -L build/LunchPad.app ]]; then
    mv build/LunchPad.app "$work/previous.app"
fi
mv "$bundle" build/LunchPad.app
echo "Built build/LunchPad.app"
