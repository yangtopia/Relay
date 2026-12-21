#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/CaptionLayout.swift Sources/Subtitle.swift Tests/CaptionTest.swift -o build/CaptionTest
build/CaptionTest
