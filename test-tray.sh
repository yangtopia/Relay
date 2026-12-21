#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library -D SCREENSHOTS Sources/*.swift Tests/TrayTest.swift -o build/TrayTest
build/TrayTest
