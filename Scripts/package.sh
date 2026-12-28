#!/bin/bash
# Build a local DMG by default. Contact Apple's notary service only on explicit opt-in.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022
if [[ -n "${NOTARY_PROFILE:-}" && ( -z "${APP_SIGN_IDENTITY:-}" || -z "${PKG_SIGN_IDENTITY:-}" ) ]]; then
    echo 'NOTARY_PROFILE requires both APP_SIGN_IDENTITY and PKG_SIGN_IDENTITY.' >&2
    exit 1
fi

./Scripts/build.sh
app="$PWD/build/LaunchPad.app"
info="$app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
minimum="$(plutil -extract LSMinimumSystemVersion raw "$info")"
identifier="$(plutil -extract CFBundleIdentifier raw "$info")"
name="LaunchPad-$version.dmg"
legacy="LunchPad-$version.dmg"

mkdir -p dist
work="$(mktemp -d "$PWD/build/package.XXXXXX")"
trap 'rm -rf "$work"' EXIT
image="$work/LaunchPad"
pkg="$image/Install LaunchPad.pkg"
dmg="$work/$name"
mkdir -p "$image" "$work/root"

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    ditto -c -k --keepParent "$app" "$work/LaunchPad.zip"
    notarize "$work/LaunchPad.zip" "$app"
fi

# A non-relocatable payload ensures Installer never updates a copy on a mounted DMG.
ditto "$app" "$work/root/LaunchPad.app"
pkgbuild --analyze --root "$work/root" "$work/components.plist"
plutil -replace 0.BundleIsRelocatable -bool false "$work/components.plist"
plutil -replace 0.BundleHasStrictIdentifier -bool true "$work/components.plist"
plutil -replace 0.BundleIsVersionChecked -bool true "$work/components.plist"
plutil -replace 0.BundleOverwriteAction -string upgrade "$work/components.plist"
pkgbuild --root "$work/root" --component-plist "$work/components.plist" \
    --identifier "$identifier.pkg" --version "$version" --ownership recommended \
    --install-location /Applications "$work/LaunchPad.pkg"

# Limit installation to the system-wide Applications folder on the startup disk.
cat > "$work/Distribution.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<installer-gui-script minSpecVersion="2">
    <title>LaunchPad</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check>
        <allowed-os-versions><os-version min="$minimum"/></allowed-os-versions>
    </volume-check>
    <choices-outline><line choice="main"/></choices-outline>
    <choice id="main" title="LaunchPad" visible="false"><pkg-ref id="$identifier.pkg"/></choice>
    <pkg-ref id="$identifier.pkg" version="$version" auth="root">#LaunchPad.pkg</pkg-ref>
</installer-gui-script>
XML
product=(productbuild --distribution "$work/Distribution.xml" --package-path "$work")
if [[ -n "${PKG_SIGN_IDENTITY:-}" ]]; then
    product+=(--sign "$PKG_SIGN_IDENTITY" --timestamp)
fi
"${product[@]}" "$pkg"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    notarize "$pkg" "$pkg"
fi
pkgutil --expand-full "$pkg" "$work/check"
payload="$work/check/LaunchPad.pkg/Payload/LaunchPad.app"
codesign --verify --strict --all-architectures "$payload"
diff -qr "$app" "$payload"

# The 1.1.0 updater opens this exact path. Keep the extra installer out
# of Finder and copy it only after signing and stapling are complete.
ditto "$pkg" "$image/Install LunchPad.pkg"
chflags hidden "$image/Install LunchPad.pkg"
ditto "$app" "$image/LaunchPad.app"
ln -s /Applications "$image/Applications"
guide="$image/安裝說明 – Install.txt"
cp -X Resources/Install.txt "$guide"
if [[ -z "${NOTARY_PROFILE:-}" ]]; then
    cat >> "$guide" <<'TEXT'


此版未經 Apple 公證，macOS 可能會阻擋開啟。請先確認檔案來源。
This build is not notarized by Apple. macOS may block it. Verify its origin first.
TEXT
    if [[ -z "${APP_SIGN_IDENTITY:-}" ]]; then
        printf 'LaunchPad.app 使用本機臨時簽章。The app is ad hoc signed.\n' >> "$guide"
    fi
    if [[ -z "${PKG_SIGN_IDENTITY:-}" ]]; then
        printf '安裝包未簽署。The installer package is unsigned.\n' >> "$guide"
    fi
fi

cp -X build/AppIcon.icns "$image/.VolumeIcon.icns"
SetFile -a C "$image"
if diskutil image create from --help 2>&1 | grep -q -- '--volumeName'; then
    diskutil image create from --format UDZO --volumeName LaunchPad "$image" "$dmg"
else
    hdiutil create -volname LaunchPad -fs HFS+ -srcfolder "$image" -format UDZO "$dmg"
fi
if [[ -n "${APP_SIGN_IDENTITY:-}" ]]; then
    codesign --sign "$APP_SIGN_IDENTITY" --timestamp --identifier "$identifier.dmg" "$dmg"
    codesign --verify --verbose "$dmg"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    notarize "$dmg" "$dmg"
fi
hdiutil verify -quiet "$dmg"
# Publish both as regular GitHub release assets for the two updater names.
cp "$dmg" "$work/$legacy"
(
    cd "$work"
    for asset in "$name" "$legacy"; do
        shasum -a 256 "$asset" > "$asset.sha256"
    done
)
mv "$dmg" "$dmg.sha256" "$work/$legacy" "$work/$legacy.sha256" dist/
echo "Built dist/$name and dist/$legacy"
