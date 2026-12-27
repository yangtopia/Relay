#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
[[ -x build/VoiceKit/MacOS/Kokoro ]] || ./voice-build.sh
say -v Samantha -o build/test-en.aiff 'The weather is beautiful today.'
say -v Yuna -o build/test-ko.aiff '오늘은 날씨가 정말 좋습니다.'
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/Audio.swift Sources/Microphone.swift Sources/Listening.swift Sources/Separation.swift Sources/Speaker.swift Sources/CaptionLayout.swift Sources/Subtitle.swift Sources/Kokoro.swift Tests/Smoke.swift -o build/Smoke
build/Smoke
