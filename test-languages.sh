#!/bin/zsh
set -eu
cd "${0:A:h}"
[[ -x build/VoiceKit/MacOS/Language && build/VoiceKit/MacOS/Language -nt Voice/Language.cpp && build/VoiceKit/MacOS/SpeakerID -nt Voice/SpeakerID.cpp ]] || ./voice-build.sh
say -v Kyoko -o build/jp.aiff 'こんにちは。今日はとてもいい天気ですね。明日の会議は何時からですか？'
say -v Samantha -o build/enlong.aiff 'Hello. The weather is beautiful today. What time does our meeting start tomorrow?'
ffmpeg -loglevel error -i build/enlong.aiff -i build/jp.aiff -filter_complex '[0:a]apad=pad_dur=0.7[e];[1:a]apad=pad_dur=0.7[j];[e][j][0:a]concat=n=3:v=0:a=1' -ar 16000 -ac 1 -y build/mixed.wav
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/Bilingual.swift -o build/Bilingual
NSUnbufferedIO=YES build/Bilingual "$@"
