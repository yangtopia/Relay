#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
[[ -x build/VoiceKit/MacOS/Activity && build/VoiceKit/MacOS/Activity -nt Voice/Activity.cpp && -x build/VoiceKit/MacOS/Separate && build/VoiceKit/MacOS/Separate -nt Voice/Separate.cpp ]] || ./voice-build.sh
say -v Daniel -o build/overlap-a.aiff 'What time does our meeting start tomorrow?'
say -v Samantha -o build/overlap-b.aiff 'Hello. The weather is really nice today.'
say -v Kyoko -o build/overlap-jp.aiff '今日はとてもいい天気ですね。'
for side in a b jp; do
    ffmpeg -nostdin -loglevel error -y -i "build/overlap-$side.aiff" -ar 16000 -ac 1 -f s16le "build/overlap-$side.pcm"
done
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/Overlap.swift -o build/Overlap
NSUnbufferedIO=YES build/Overlap "$@"
