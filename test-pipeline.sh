#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
if [[ ( " $* " == *" --synthesis "* || " $* " == *" --silent-loop "* ) && ! -x build/VoiceKit/MacOS/Kokoro ]]; then
    ./voice-build.sh
fi
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/Pipeline.swift -o build/Pipeline
NSUnbufferedIO=YES build/Pipeline "$@"
