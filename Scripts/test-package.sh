#!/bin/bash
# Check the release files built by package.sh without installing or launching the app.
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
current="LaunchPad-$version.dmg"
legacy="LunchPad-$version.dmg"
cd dist
for image in "$current" "$legacy"; do
    if [[ ! -f "$image" || -L "$image" || $(stat -f %z "$image") -gt 100000000 ]]; then
        echo "Invalid release asset: $image" >&2
        exit 1
    fi
    shasum -a 256 "$image" | diff -u "$image.sha256" -
done
cmp "$current" "$legacy"

# Follow the same mount and package lookup as LunchPad 1.1.0.
work="$(mktemp -d "${TMPDIR:-/tmp}/LaunchPad-package.XXXXXX")"
volume="$work/volume"
cleanup() {
    if [[ -d "$volume" ]]; then hdiutil detach -quiet "$volume"; fi
    rm -rf "$work"
}
trap cleanup EXIT
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$volume" "$legacy"
pkg="$volume/Install LunchPad.pkg"
cmp "$volume/Install LaunchPad.pkg" "$pkg"
/usr/sbin/installer -pkginfo -pkg "$pkg"
pkgutil --expand-full "$pkg" "$work/check"
payload="$work/check/LaunchPad.pkg/Payload/LaunchPad.app"
if [[ "$(plutil -extract CFBundleShortVersionString raw "$payload/Contents/Info.plist")" != "$version" ]]; then
    echo "Installer payload does not match version $version" >&2
    exit 1
fi
codesign --verify --strict --all-architectures "$payload"
diff -qr "$volume/LaunchPad.app" "$payload"
echo "Verified LaunchPad and LunchPad downloads and installers for $version"
