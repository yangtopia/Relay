#!/bin/zsh
set -eu
cd "${0:A:h}"
[[ -x build/VoiceKit/MacOS/SpeakerID && build/VoiceKit/MacOS/SpeakerID -nt Voice/SpeakerID.cpp ]] || ./voice-build.sh
mkdir -p build
say -v Samantha -o build/caption-a.aiff 'Hello. The weather is beautiful today.'
say -v Samantha -o build/caption-b.aiff 'What time does our meeting start tomorrow?'
say -v Samantha -o build/caption-c.aiff 'We cannot approve the release today.'
say -v Samantha -o build/caption-d.aiff 'The new version costs thirty five dollars.'
say -v Samantha -r 164 -o build/caption-long.aiff 'Before we start the meeting I would like to go over the schedule for this week, and I also want to make sure everyone has had the chance to review the new documents that were sent out last night.'
ffmpeg -loglevel error -i build/caption-a.aiff -i build/caption-b.aiff -i build/caption-c.aiff -i build/caption-d.aiff -filter_complex '[0:a]apad=pad_dur=0.8,asplit[a][e];[1:a]apad=pad_dur=0.8[b];[2:a]apad=pad_dur=0.8[c];[3:a]apad=pad_dur=0.8[d];[a][b][c][d][e]concat=n=5:v=0:a=1,apad=pad_dur=2' -ar 16000 -ac 1 -y build/caption-plain.wav
ffmpeg -loglevel error -i build/caption-long.aiff -af 'apad=pad_dur=2.8' -ar 16000 -ac 1 -y build/caption-long.wav
swiftc -swift-version 5 -target arm64-apple-macos26.0 Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift Tests/CaptionLatency.swift -o build/CaptionLatency
NSUnbufferedIO=YES build/CaptionLatency build/caption-plain.wav
NSUnbufferedIO=YES build/CaptionLatency build/caption-long.wav --long
