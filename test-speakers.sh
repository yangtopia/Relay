#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/Speaker.swift Sources/Subtitle.swift Sources/CaptionLayout.swift Tests/SpeakerTest.swift -o build/SpeakerTest
build/SpeakerTest "$@"
