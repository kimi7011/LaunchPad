#!/bin/bash
# Build a universal app using only Apple's command line tools.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022

mkdir -p build
work="$(mktemp -d "$PWD/build/compile.XXXXXX")"
trap 'rm -rf "$work"' EXIT
bundle="$work/LaunchPad.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"

plutil -lint Resources/Info.plist
minimum="$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)"
cp -X Resources/Info.plist "$bundle/Contents/Info.plist"
./Scripts/icon.sh
cp -X build/AppIcon.icns "$bundle/Contents/Resources/AppIcon.icns"
cp -X LICENSE "$bundle/Contents/Resources/LICENSE"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
architectures=(arm64 x86_64)
for arch in "${architectures[@]}"; do
    echo "Compiling LaunchPad for $arch"
    xcrun swiftc -sdk "$sdk" -target "$arch-apple-macosx$minimum" \
        -swift-version 5 -parse-as-library -module-name LaunchPad \
        -O -whole-module-optimization Sources/*.swift -o "$work/$arch"
done
binary="$bundle/Contents/MacOS/LaunchPad"
xcrun lipo -create "$work/arm64" "$work/x86_64" -output "$binary"
# Some Command Line Tools versions parse the second architecture as another file.
for arch in "${architectures[@]}"; do
    xcrun lipo "$binary" -verify_arch "$arch"
done

if [[ -n "${APP_SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$APP_SIGN_IDENTITY" --timestamp --options runtime "$bundle"
else
    codesign --force --sign - --timestamp=none --options runtime "$bundle"
fi
codesign --verify --strict --all-architectures --verbose=2 "$bundle"

# Publish only after both builds and the signature check succeeded.
if [[ -e build/LaunchPad.app || -L build/LaunchPad.app ]]; then
    mv build/LaunchPad.app "$work/previous.app"
fi
mv "$bundle" build/LaunchPad.app
echo "Built build/LaunchPad.app"
