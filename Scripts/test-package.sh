#!/bin/bash
# Check the release files built by package.sh without installing or launching the app.
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
image="LaunchPad-$version.dmg"
legacy="LunchPad-$version.dmg"
cd dist
if [[ ! -f "$image" || -L "$image" || $(stat -f %z "$image") -gt 100000000 ]]; then
    echo "Invalid release asset: $image" >&2
    exit 1
fi
if [[ -e "$legacy" || -e "$legacy.sha256" ]]; then
    echo "Unexpected duplicate LunchPad release files for $version" >&2
    exit 1
fi
shasum -a 256 "$image" | diff -u "$image.sha256" -

work="$(mktemp -d "${TMPDIR:-/tmp}/LaunchPad-package.XXXXXX")"
volume="$work/volume"
cleanup() {
    if [[ -d "$volume" ]]; then hdiutil detach -quiet "$volume"; fi
    rm -rf "$work"
}
trap cleanup EXIT
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$volume" "$image"
pkg="$volume/Install LaunchPad.pkg"
if [[ -e "$volume/Install LunchPad.pkg" ]]; then
    echo "Unexpected duplicate installer in $image" >&2
    exit 1
fi
/usr/sbin/installer -pkginfo -pkg "$pkg"
pkgutil --expand-full "$pkg" "$work/check"
payload="$work/check/LaunchPad.pkg/Payload/LaunchPad.app"
if [[ "$(plutil -extract CFBundleShortVersionString raw "$payload/Contents/Info.plist")" != "$version" ]]; then
    echo "Installer payload does not match version $version" >&2
    exit 1
fi
codesign --verify --strict --all-architectures "$payload"
diff -qr "$volume/LaunchPad.app" "$payload"
echo "Verified the LaunchPad download and installer for $version"
