#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun swiftc -swift-version 5 Sources/Catalog.swift Sources/Layout.swift Sources/Startup.swift Tests/StartupTests.swift -o build/startup-tests
./build/startup-tests
xcrun swiftc -swift-version 5 Sources/Catalog.swift Sources/Layout.swift Tests/ModelTests.swift -o build/model-tests
./build/model-tests --installed
xcrun swiftc -swift-version 5 Sources/Catalog.swift Sources/Layout.swift Sources/LayoutImport.swift Tests/LibraryTests.swift -o build/library-tests
./build/library-tests
xcrun swiftc -swift-version 5 Sources/PinchDetector.swift Tests/PinchTests.swift -o build/pinch-tests
./build/pinch-tests
xcrun swiftc -swift-version 5 Sources/Trackpad.swift Sources/PinchDetector.swift Tests/FrameTests.swift -o build/frame-tests
./build/frame-tests
xcrun swiftc -swift-version 5 Sources/TrackpadConnection.swift Tests/TrackpadConnectionTests.swift -o build/trackpad-connection-tests
./build/trackpad-connection-tests
inputs=()
for file in Sources/*.swift; do
    if [[ "$file" != "Sources/Application.swift" ]]; then inputs+=("$file"); fi
done
xcrun swiftc -swift-version 5 -parse-as-library "${inputs[@]}" Tests/LauncherTests.swift -o build/launcher-tests
./build/launcher-tests "$@"
xcrun swiftc -swift-version 5 -parse-as-library Sources/Updates.swift Sources/Visuals.swift Sources/Catalog.swift Sources/Grid.swift Sources/Layout.swift Tests/UpdateTests.swift -o build/update-tests
./build/update-tests
