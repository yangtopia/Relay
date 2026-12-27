#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/Sentences.swift -o build/SentenceTests
build/SentenceTests "$@"
