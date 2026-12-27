# Dependencies and source code

Relay's original Swift, C++ and build code is licensed under the [MIT License](LICENSE). Third-party code, data and voice weights retain their own terms. The downloadable app includes notices in Contents/Resources/Notices. The version and integrity checks are in setup-voice.sh and Distribution/notices.txt.

| Component | Upstream and source |
| --- | --- |
| sherpa-onnx 1.12.30 | [Source and CMake recipes](https://github.com/k2-fsa/sherpa-onnx/tree/v1.12.30) · Apache-2.0 for upstream code |
| ONNX Runtime 1.23.2 | [Source](https://github.com/microsoft/onnxruntime/tree/v1.23.2) · MIT and bundled third-party notices |
| Kokoro v1.0 | [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) · [model package, voices and data](https://github.com/k2-fsa/sherpa-onnx/releases/tag/tts-models) · Apache-2.0 model weights |
| pyannote segmentation 3.0 | [Model card](https://huggingface.co/pyannote/segmentation-3.0) · [sherpa-onnx conversion](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-segmentation-models) · MIT © 2022 CNRS · Activity-LICENSE in Resources |
| Silero VAD 16 kHz | [Model and source](https://github.com/snakers4/silero-vad/tree/446da2ad95fc90d67a3b12e12ea3f5410b9b3ec4) · MIT · Silero Team |
| Smart Turn v3.2 CPU | [Weights](https://huggingface.co/pipecat-ai/smart-turn-v3/tree/f766f81d3cfdf7737ac64aad813d91bbfd56bf93) · [Source](https://github.com/pipecat-ai/smart-turn) · BSD-2-Clause · Daily |
| Conv-TasNet Libri2Mix sepclean 16 kHz | [Original model by Joris Cosentino](https://huggingface.co/JorisCos/ConvTasNet_Libri2Mix_sepclean_16k) · [ONNX conversion by welcomyou](https://huggingface.co/welcomyou/convtasnet-libri2mix-16k-onnx/tree/da50e0fa7789356790994bc898290134fef5d42d) · [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) · The ONNX file is bundled unchanged under this license as tasnet.onnx. |
| Whisper tiny | [Source](https://github.com/openai/whisper/tree/v20250625) · [ONNX conversion](https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models) · MIT |
| 3D-Speaker CAM++ | [3D-Speaker project](https://github.com/modelscope/3D-Speaker) · [speaker model package](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models) |
| Piper phonemizer | [Exact source archive](https://github.com/csukuangfj/piper-phonemize/archive/78a788e0b719013401572d70fef372e77bff8e43.zip) · MIT wrapper |
| eSpeak NG | [Exact source archive](https://github.com/csukuangfj/espeak-ng/archive/f6fed6c58b5e0998b8e68c6610125e2d07d595a7.zip) · GPL-3.0 or later |

## Rebuilding the speech tools

The prebuilt sherpa-onnx runtime includes eSpeak NG. Its GPL terms apply to the combined components. The complete text is distributed as espeak-ng-COPYING. The app communicates with standalone helper processes over pipes. Source for these helpers is in Voice. See the [macOS build](https://github.com/k2-fsa/sherpa-onnx/tree/v1.12.30/.github/workflows), [pinned eSpeak recipe](https://github.com/k2-fsa/sherpa-onnx/blob/v1.12.30/cmake/espeak-ng-for-piper.cmake) and [pinned Piper recipe](https://github.com/k2-fsa/sherpa-onnx/blob/v1.12.30/cmake/piper-phonemize.cmake). Relay selects the arm64 slices and re-signs them. Use voice-build.sh to link the C++ helpers against build/engine. The neural model downloads are verified with SHA-256. No warranty is provided.

BlackHole 2ch is independently obtained from [Existential Audio](https://existential.audio/blackhole/) and is not bundled. Apple voices, speech recognition and translation are operating system services.
