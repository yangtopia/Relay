#!/bin/zsh
set -eu
cd "${0:A:h}"
[[ -x build/VoiceKit/MacOS/Activity && build/VoiceKit/MacOS/Activity -nt Voice/Activity.cpp && -x build/VoiceKit/MacOS/SpeakerID && build/VoiceKit/MacOS/SpeakerID -nt Voice/SpeakerID.cpp ]] || ./voice-build.sh
make_sample() {
    say -v "$1" -o "build/group-$2.aiff" "$3"
    ffmpeg -loglevel error -y -i "build/group-$2.aiff" -ar 16000 -ac 1 "build/group-$2.wav"
}
make_sample Samantha a1 'Can you hear me clearly?'
make_sample Daniel b1 'I would like to share my screen.'
make_sample Moira c1 'When does the next meeting start?'
make_sample Samantha a2 'I would like to share my screen.'
make_sample Daniel b2 'When does the next meeting start?'
make_sample Moira c2 'Can you hear me clearly?'
ffmpeg -loglevel error -y -f lavfi -i anullsrc=sample_rate=16000:channel_layout=mono -t 1.5 build/group-quiet.wav
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/VoiceGroups.swift -o build/VoiceGroups
NSUnbufferedIO=YES build/VoiceGroups
