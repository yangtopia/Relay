#!/bin/zsh
# Does not open a microphone, a call, the screen, or any output device.
set -euo pipefail
cd "${0:A:h}"
if [[ ${1:-} == --records && $# == 1 ]]; then
    python3 -B Tests/Dialogue/verify.py docs/dialogue --counts
    exit 0
fi
[[ $# == 0 || ( $# == 1 && $1 == --refresh-timing ) ]] || { echo 'Usage: ./test-dialogue.sh [--records|--refresh-timing]' >&2; exit 2; }
base=1462c3b3db480b6ee1b70ed5c17dfd415bbe0269
git cat-file -e "$base^{commit}"
git diff --quiet "$base" -- Voice/Separate.cpp Voice/SpeakerID.cpp Voice/models.txt || {
    echo "Rebuild both sets of helpers if the shared model or binaries change." >&2
    exit 1
}
mkdir -p build
run=$(mktemp -d "$PWD/build/dialogue.XXXXXXXX")
echo "Local recordings and results in $run"
export RELAY_DIALOGUE_DIR="$run"
mkdir -p "$run"/{old,final,timing,reference}
git archive "$base" Sources | tar xf - -C "$run/reference"
python3 -m venv "$run/env"
py="$run/env/bin/python"
"$py" -m pip install -r Tests/Dialogue/requirements.txt
"$py" -B Tests/Dialogue/prepare.py
./voice-build.sh
ln -s "$PWD/build/VoiceKit" "$run/VoiceKit"
swiftOptions=(-swift-version 5 -O -whole-module-optimization -target arm64-apple-macos26.0)
for tool in Measure Captions; do
    swiftc "${swiftOptions[@]}" "$run/reference"/Sources/{Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift "Tests/Dialogue/$tool.swift" -o "$run/old-$tool"
    swiftc "${swiftOptions[@]}" Sources/{Activity,Audio,Microphone,Listening,Separation,Speaker,CaptionLayout,Subtitle,Kokoro}.swift "Tests/Dialogue/$tool.swift" -o "$run/final-$tool"
done
files=("$run"/pcm/*.pcm)
(( ${#files} == 100 ))
if [[ ${1:-} == --refresh-timing ]]; then
    "$run/old-Captions" "$run" timing "${files[@]}"
else
    "$py" -B Tests/Dialogue/verify.py --restore-timing "$run/timing"
fi
for version in old final; do
    "$run/$version-Captions" "$run" "$version" "${files[@]}"
    "$run/$version-Measure" "$run/$version" "${files[@]}"
done
"$py" -B Tests/Dialogue/report.py "$run/results"
"$py" -B Tests/Dialogue/verify.py "$run/results" --counts --bootstrap
echo "Result CSVs: $run/results"
