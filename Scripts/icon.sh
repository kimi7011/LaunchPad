#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/AppIcon.iconset
xcrun swift Scripts/Icon.swift build/AppIcon.iconset
iconutil --convert icns --output build/AppIcon.icns build/AppIcon.iconset
