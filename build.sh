#!/bin/zsh
set -eu
cd "${0:A:h}"
./voice-build.sh
app=build/Next/Relay.app
if [[ -d $app ]]; then mv "$app" "$(mktemp -d build/previous-build.XXXXXX)/Relay.app.bak"; fi
mkdir -p "$app/Contents"/{MacOS,Frameworks,Resources}
cp build/VoiceKit/MacOS/{Kokoro,Language,SpeakerID,Turns,Separate,Activity} "$app/Contents/MacOS/"
cp build/VoiceKit/Frameworks/{libonnxruntime.1.23.2.dylib,libsherpa-onnx-c-api.dylib} "$app/Contents/Frameworks/"
cp -R build/VoiceKit/Resources/{model.onnx,voices.bin,tokens.txt,LICENSE,espeak-ng-data,lexicon-us-en.txt,speaker-campplus.onnx,tiny-encoder.int8.onnx,tiny-decoder.int8.onnx,silero.onnx,smart-turn.onnx,tasnet.onnx,activity.onnx,Activity-LICENSE} "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
swift Voice/Icon.swift
iconutil -c icns build/Relay.iconset -o "$app/Contents/Resources/Relay.icns"
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/Relay"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
if pgrep -f '/Relay.app/Contents/MacOS/Relay$' >/dev/null; then
    echo 'Relay를 종료한 뒤 ./build.sh를 다시 실행하세요. 새 빌드는 build/Next/Relay.app에 있습니다.'
    exit 0
fi
if [[ -d build/Relay.app ]]; then mv build/Relay.app "build/Previous-$(date +%s).app.bak"; fi
mv "$app" build/Relay.app
