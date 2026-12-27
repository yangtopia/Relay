#!/bin/zsh
set -eu
cd "${0:A:h}"
[[ -x build/VoiceKit/MacOS/Turns && build/VoiceKit/MacOS/Turns -nt Voice/Turns.cpp && -x build/VoiceKit/MacOS/Kokoro && -x build/VoiceKit/MacOS/Language && build/VoiceKit/MacOS/Language -nt Voice/Language.cpp ]] || ./voice-build.sh
say -v Yuna -o build/speed.aiff '안녕하세요. 오늘은 날씨가 정말 좋습니다.'
if [[ " $* " == *" --twice "* ]]; then
    say -v Yuna -o build/speed2.aiff '내일 회의는 몇 시에 시작합니까?'
    ffmpeg -loglevel error -i build/speed.aiff -i build/speed2.aiff -filter_complex '[0:a]apad=pad_dur=1[a];[1:a]apad=pad_dur=3[b];[a][b]concat=n=2:v=0:a=1' -ar 16000 -ac 1 -y build/speed.wav
else
    ffmpeg -loglevel error -i build/speed.aiff -af 'apad=pad_dur=7' -ar 16000 -ac 1 -y build/speed.wav
fi
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/GateCheck.swift Tests/Latency.swift -o build/Latency
NSUnbufferedIO=YES build/Latency "$@"
