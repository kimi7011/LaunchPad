#!/bin/bash
# Explicit list so screenshots, local build output and signing keys stay out of the archive.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build dist
work="$(mktemp -d "$PWD/build/sources.XXXXXX")"
trap 'rm -rf "$work"' EXIT
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
name="LaunchPad-$version"
folder="$work/$name"
archive="$name-source.zip"
mkdir -p "$folder"/{Scripts,Resources,Sources,Tests}
cp -X .gitignore LICENSE README.md GUIDE.md "$folder/"
cp -X Scripts/*.sh Scripts/Icon.swift "$folder/Scripts/"
cp -X Resources/Info.plist Resources/Install.txt "$folder/Resources/"
cp -X Sources/*.swift "$folder/Sources/"
cp -X Tests/*.swift "$folder/Tests/"
(cd "$work" && zip -qrX "$archive" "$name" && unzip -tq "$archive")
mv "$work/$archive" dist/
(cd dist && shasum -a 256 "$archive" > "$archive.sha256")
echo "Built dist/$archive"
