#!/bin/zsh
set -eu
cd "${0:A:h}"
[[ -x build/VoiceKit/MacOS/Turns && build/VoiceKit/MacOS/Turns -nt Voice/Turns.cpp && -x build/VoiceKit/MacOS/Kokoro && -x build/VoiceKit/MacOS/Language && build/VoiceKit/MacOS/Language -nt Voice/Language.cpp ]] || ./voice-build.sh
mkdir -p build
say -v Yuna -o build/repeat1.aiff '안녕하세요. 제 목소리가 잘 들리시나요?'
say -v Samantha -o build/repeat2.aiff 'Hello, can you hear my voice clearly?'
say -v Yuna -o build/repeat3.aiff '네.'
say -v Kyoko -o build/repeat-jp.aiff 'こんにちは。私の声が聞こえますか？'
say -v Samantha -o build/repeat-thanks.aiff 'Thank you.'
say -v Samantha -o build/repeat-en-long.aiff 'The weather is beautiful today. What time does the meeting start tomorrow?'
say -v Yuna -o build/repeat-mixed.aiff '구글 미트 링크를 보내 주세요.'
ffmpeg -loglevel error -i build/repeat1.aiff -i build/repeat2.aiff -i build/repeat3.aiff -filter_complex '[0:a]apad=pad_dur=1.4[a];[1:a]volume=0.3,apad=pad_dur=1.0[b];[2:a]apad=pad_dur=0.8,asplit[c][d];[a][b][c][d][0:a]concat=n=5:v=0:a=1,apad=pad_dur=6' -ar 16000 -ac 1 -y build/check-repeat.wav
say -v Kyoko -o build/brief-ja.aiff 'はい。'
say -v Yuna -o build/brief-agree.aiff '맞아요.'
say -v Yuna -o build/brief-okay.aiff '어.'
say -v Samantha -o build/brief-en.aiff 'Yes.'
say -v Samantha -o build/brief-no.aiff 'No.'
ffmpeg -loglevel error -y -i build/brief-ja.aiff -i build/brief-agree.aiff -i build/brief-okay.aiff -i build/repeat3.aiff -i build/brief-en.aiff -i build/brief-no.aiff -filter_complex '[0:a]volume=0.25,adelay=500,apad=pad_dur=1[a];[1:a]volume=0.25,apad=pad_dur=1[b];[2:a]volume=0.25,apad=pad_dur=1[c];[3:a]volume=0.25,apad=pad_dur=1[d];[4:a]volume=0.25,apad=pad_dur=1[e];[5:a]volume=0.25,apad=pad_dur=1.5[f];[a][b][c][d][e][f]concat=n=6:v=0:a=1' -ar 16000 -ac 1 build/check-brief.wav
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/GateCheck.swift Tests/Replay.swift -o build/Replay
NSUnbufferedIO=YES build/Replay
