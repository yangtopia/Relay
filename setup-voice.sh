#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
cd build
download() {
    if [[ ! -f $1 ]]; then
        curl -fLSs --retry 3 "https://github.com/k2-fsa/sherpa-onnx/releases/download/$2" -o "$1.partial"
        mv "$1.partial" "$1"
    fi
    echo "$3  $1" | shasum -a 256 -c -
    if [[ ! -f $4/.verified-$3 ]]; then
        mkdir -p "$4"
        tar xf "$1" --strip-components=1 -C "$4"
        touch "$4/.verified-$3"
    fi
}
download engine.tbz v1.12.30/sherpa-onnx-v1.12.30-osx-universal2-shared.tar.bz2 58dae0f501ffbad75a02872bbb9d49be238f313080340b0b8e902ba10f8b75e6 engine
# The upstream archive was repacked. Both verified versions contain the
# same files used by Relay, including the voice table and the model weights.
model_sha=554078e536e7f426be00f3bda601307dbc26b3baa3607af962abe61fe167c25c
previous_sha=60703707bc05ccd48d60e1eb723f38b07d6e474795a0b6a588d7220400e0f7a4
if [[ -f model.tbz ]] && echo "$previous_sha  model.tbz" | shasum -a 256 -c -s; then
    model_sha=$previous_sha
fi
download model.tbz tts-models/kokoro-multi-lang-v1_0.tar.bz2 "$model_sha" model
download whisper.tbz asr-models/sherpa-onnx-whisper-tiny.tar.bz2 c46116994e539aa165266d96b325252728429c12535eb9d8b6a2b10f129e66b1 whisper
download segmentation.tbz speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2 24615ee884c897d9d2ba09bb4d30da6bb1b15e685065962db5b02e76e4996488 segmentation
echo "220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079  segmentation/model.onnx" | shasum -a 256 -c -
echo "14d7016ad68e7394d6e6b78d96cc2ae431c905287b89674cfdf021e79e62b8ba  segmentation/LICENSE" | shasum -a 256 -c -
speaker=3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx
if [[ ! -f "$speaker" ]]; then
    curl -fLSs --retry 3 "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/$speaker" -o "$speaker.partial"
    mv "$speaker.partial" "$speaker"
fi
echo "53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b  $speaker" | shasum -a 256 -c -

# Pinned ONNX headers match the runtime already linked by sherpa-onnx.
mkdir -p inference
while read -r sha name url; do
    file="inference/$name"
    if [[ ! -f "$file" ]]; then
        curl -fsSL --retry 3 "$url" -o "$file.partial"
        echo "$sha  $file.partial" | shasum -a 256 -c -
        mv "$file.partial" "$file"
    fi
    echo "$sha  $file" | shasum -a 256 -c -
done < ../Voice/models.txt
