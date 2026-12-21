#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build docs/screenshots
swift Voice/Icon.swift
swiftc -swift-version 5 -target arm64-apple-macos26.0 -D SCREENSHOTS -parse-as-library Sources/*.swift Tests/Screenshots.swift Tests/Showcase.swift -o build/Screenshots
build/Screenshots
