#!/bin/zsh
# Reproduce the published sample in order. Only the first argument is a count.
set -euo pipefail
cd "${0:A:h}"
limit=${1:-100}
[[ "$limit" == <1-100> ]] || { echo "Usage: ./test-video-study.sh [1..100]" >&2; exit 2; }
mkdir -p build/video-study
[[ -x build/VoiceKit/MacOS/SpeakerID && -x build/VoiceKit/MacOS/Turns && build/VoiceKit/MacOS/Turns -nt Voice/Turns.cpp ]] || ./voice-build.sh
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 Sources/{Audio,Microphone,Listening,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/VideoStudy/Measure.swift -o build/Measure
python3 -B Tests/VideoStudy/prepare.py build/video-study --count "$limit"
python3 -B Tests/VideoStudy/evaluate.py build/video-study --count "$limit"
python3 -B Tests/VideoStudy/report.py build/video-study build/video-study/results.csv
