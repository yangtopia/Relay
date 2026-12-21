#include <sherpa-onnx/c-api/c-api.h>
#include <cstdint>
#include <iostream>
#include <vector>

// Input is a bounded window of 16 kHz mono PCM16 prefixed by the sample
// count. Output is the vector dimension followed by that many float32s.
// No audio or speaker profiles are written to disk.
int main() {
    SherpaOnnxSpeakerEmbeddingExtractorConfig config{};
    config.model = "speaker-campplus.onnx";
    config.num_threads = 2;
    config.provider = "cpu";
    const auto model = SherpaOnnxCreateSpeakerEmbeddingExtractor(&config);
    if (!model) return 1;
    const int32_t dim = SherpaOnnxSpeakerEmbeddingExtractorDim(model);
    uint32_t n;
    while (std::cin.read(reinterpret_cast<char*>(&n),4) && n > 0 && n <= 48000) {
        std::vector<int16_t> pcm(n);
        if (!std::cin.read(reinterpret_cast<char*>(pcm.data()),2*n)) break;
        std::vector<float> audio(n);
        for (size_t i=0; i<n; ++i) audio[i] = pcm[i] / 32768.f;
        const auto stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(model);
        if (!stream) break;
        SherpaOnnxOnlineStreamAcceptWaveform(stream,16000,audio.data(),n);
        SherpaOnnxOnlineStreamInputFinished(stream);
        const float *features = SherpaOnnxSpeakerEmbeddingExtractorIsReady(model,stream)
            ? SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(model,stream) : nullptr;
        const int32_t count = features ? dim : 0;
        std::cout.write(reinterpret_cast<const char*>(&count),4);
        if (features) {
            std::cout.write(reinterpret_cast<const char*>(features),count*sizeof(float));
            SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(features);
        }
        std::cout.flush();
        SherpaOnnxDestroyOnlineStream(stream);
    }
    SherpaOnnxDestroySpeakerEmbeddingExtractor(model);
}
