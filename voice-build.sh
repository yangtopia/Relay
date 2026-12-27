#!/bin/zsh
set -eu
cd "${0:A:h}"
./setup-voice.sh
root=build/VoiceKit
mkdir -p "$root"/{MacOS,Frameworks,Resources}
for lib in libonnxruntime.1.23.2.dylib libsherpa-onnx-c-api.dylib; do
    lipo -thin arm64 build/engine/lib/$lib -output "$root/Frameworks/$lib"
    codesign -f -s - "$root/Frameworks/$lib"
done
clang++ -std=c++17 -O2 Voice/Kokoro.cpp -Ibuild/engine/include -Lbuild/engine/lib -lsherpa-onnx-c-api -Wl,-rpath,@executable_path/../Frameworks -o "$root/MacOS/Kokoro"
cp -R build/model/{model.onnx,voices.bin,tokens.txt,LICENSE,espeak-ng-data,lexicon-us-en.txt} "$root/Resources/"
clang++ -std=c++17 -O2 Voice/Language.cpp -Ibuild/engine/include -Lbuild/engine/lib -lsherpa-onnx-c-api -Wl,-rpath,@executable_path/../Frameworks -o "$root/MacOS/Language"
cp build/whisper/tiny-*.int8.onnx "$root/Resources/"
clang++ -std=c++17 -O2 Voice/SpeakerID.cpp -Ibuild/engine/include -Lbuild/engine/lib -lsherpa-onnx-c-api -Wl,-rpath,@executable_path/../Frameworks -o "$root/MacOS/SpeakerID"
cp build/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx "$root/Resources/speaker-campplus.onnx"

clang++ -std=c++17 -O3 -DACCELERATE_NEW_LAPACK -framework Accelerate -Ibuild/inference -Lbuild/engine/lib -lonnxruntime -Wl,-rpath,@executable_path/../Frameworks Voice/Turns.cpp -o "$root/MacOS/Turns"
cp build/inference/{silero,smart-turn}.onnx "$root/Resources/"

clang++ -std=c++17 -O3 -DACCELERATE_NEW_LAPACK -framework Accelerate -Ibuild/inference -Lbuild/engine/lib -lonnxruntime -Wl,-rpath,@executable_path/../Frameworks Voice/Separate.cpp -o "$root/MacOS/Separate"
cp build/inference/tasnet.onnx "$root/Resources/"

clang++ -std=c++17 -O3 -DACCELERATE_NEW_LAPACK -framework Accelerate -Ibuild/inference -Lbuild/engine/lib -lonnxruntime -Wl,-rpath,@executable_path/../Frameworks Voice/Activity.cpp -o "$root/MacOS/Activity"
cp build/segmentation/model.onnx "$root/Resources/activity.onnx"
cp build/segmentation/LICENSE "$root/Resources/Activity-LICENSE"
