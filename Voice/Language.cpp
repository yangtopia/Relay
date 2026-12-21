#include <sherpa-onnx/c-api/c-api.h>
#include <cstdint>
#include <iostream>
#include <vector>

// Input: 16 kHz mono PCM16, prefixed by a little-endian sample count.
// One byte per window. K is used only by microphone filtering.
int main() {
    SherpaOnnxSpokenLanguageIdentificationConfig config{};
    config.whisper.encoder = "tiny-encoder.int8.onnx";
    config.whisper.decoder = "tiny-decoder.int8.onnx";
    config.whisper.tail_paddings = 100;
    config.num_threads = 2;
    config.provider = "cpu";
    const auto model = SherpaOnnxCreateSpokenLanguageIdentification(&config);
    if (!model) return 1;
    uint32_t n;
    while (std::cin.read(reinterpret_cast<char*>(&n),4) && n > 0 && n <= 48000) {
        std::vector<int16_t> pcm(n);
        if (!std::cin.read(reinterpret_cast<char*>(pcm.data()),2*n)) break;
        std::vector<float> audio(n);
        for (size_t i=0;i<n;i++) audio[i] = pcm[i]/32768.f;
        auto stream = SherpaOnnxSpokenLanguageIdentificationCreateOfflineStream(model);
        SherpaOnnxAcceptWaveformOffline(stream,16000,audio.data(),n);
        auto result = SherpaOnnxSpokenLanguageIdentificationCompute(model,stream);
        std::string lang = result && result->lang ? result->lang : "";
        std::cout.put(lang == "ko" ? 'K' : lang == "ja" ? 'J' : lang == "en" ? 'E' : '?').flush();
        if (result) SherpaOnnxDestroySpokenLanguageIdentificationResult(result);
        SherpaOnnxDestroyOfflineStream(stream);
    }
    SherpaOnnxDestroySpokenLanguageIdentification(model);
}
