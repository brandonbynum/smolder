#!/bin/bash
# Tests the scanner and cleaner on a throwaway folder.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/DiskScanner.swift Sources/Cleanup.swift Sources/LowSpaceRule.swift Sources/UpdateRule.swift Tests/main.swift -o build/smolder-tests
build/smolder-tests
