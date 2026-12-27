#!/bin/zsh
# Reproduce the published sample in order. Only the first argument is a count.
set -euo pipefail
cd "${0:A:h}"
limit=${1:-100}
[[ "$limit" == <1-100> ]] || { echo "Usage: ./test-video-study.sh [1..100]" >&2; exit 2; }
folder=${RELAY_STUDY_DIR:-build/video-study}
mkdir -p "$folder"
[[ -x build/VoiceKit/MacOS/Activity && build/VoiceKit/MacOS/Activity -nt Voice/Activity.cpp && -x build/VoiceKit/MacOS/Separate && build/VoiceKit/MacOS/Separate -nt Voice/Separate.cpp && -x build/VoiceKit/MacOS/SpeakerID && -x build/VoiceKit/MacOS/Turns && build/VoiceKit/MacOS/Turns -nt Voice/Turns.cpp ]] || ./voice-build.sh
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/VideoStudy/Measure.swift -o build/Measure
python3 -B Tests/VideoStudy/prepare.py "$folder" --count "$limit"
python3 -B Tests/VideoStudy/evaluate.py "$folder" --count "$limit"
python3 -B Tests/VideoStudy/report.py "$folder" "$folder/results.csv"
if (( limit == 100 )); then
    python3 -B Tests/VideoStudy/verify.py "$folder/results.csv"
fi
