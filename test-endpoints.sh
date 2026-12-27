#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
[[ -x build/VoiceKit/MacOS/Turns && build/VoiceKit/MacOS/Turns -nt Voice/Turns.cpp ]] || ./voice-build.sh
sample_endpoint() {
    say -v "$1" -o "build/endpoint-$2.aiff" "$3"
    ffmpeg -nostdin -loglevel error -y -i "build/endpoint-$2.aiff" -ar 16000 -ac 1 -f s16le "build/endpoint-$2.pcm"
}
sample_endpoint Yuna ko '내일 회의는 몇 시에 시작합니까?'
sample_endpoint Samantha en 'What time does our meeting start tomorrow?'
sample_endpoint Kyoko ja '明日の会議は何時からですか？'
sample_endpoint Yuna brief '네.'
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/Endpoints.swift -o build/Endpoints
NSUnbufferedIO=YES build/Endpoints
