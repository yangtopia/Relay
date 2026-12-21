#include <sherpa-onnx/c-api/c-api.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <iostream>
#include <string>
#include <vector>

// stdin: speaker speed text LF. stdout: one PCM WAV per line, no log text.
static void number(uint32_t x, int bytes = 4) {
    std::cout.write(reinterpret_cast<const char*>(&x), bytes);
}

int main() {
    SherpaOnnxOfflineTtsConfig config{};
    config.model.num_threads = 4;
    config.model.provider = "cpu";
    config.max_num_sentences = 1;
    config.silence_scale = 0.65f;
    auto& model = config.model.kokoro;
    model.model = "model.onnx";
    model.tokens = "tokens.txt";
    model.voices = "voices.bin";
    model.data_dir = "espeak-ng-data";
    model.lexicon = "lexicon-us-en.txt";
    model.lang = "en-us";
    model.length_scale = 1;
    auto engine = SherpaOnnxCreateOfflineTts(&config);
    if (!engine) return 1;
    int speaker;
    float speed;
    std::string line;
    while (std::cin >> speaker >> speed && std::getline(std::cin, line)) {
        if (speaker < 0 || speaker > 19 || speed < 0.8 || speed > 1.25 || line.size() > 32768) break;
        auto audio = SherpaOnnxOfflineTtsGenerate(engine, line.c_str(), speaker, speed);
        if (!audio || audio->n <= 0) break;
        const int bytes = audio->n * 2;
        std::vector<int16_t> samples(audio->n);
        for (int i = 0; i < audio->n; ++i)
            samples[i] = std::lround(std::clamp(audio->samples[i], -1.f, 1.f) * 32767);
        std::cout << "RIFF"; number(bytes + 36);
        std::cout << "WAVEfmt "; number(16); number(1,2); number(1,2);
        number(audio->sample_rate); number(audio->sample_rate*2); number(2,2); number(16,2);
        std::cout << "data"; number(bytes);
        std::cout.write(reinterpret_cast<const char*>(samples.data()), bytes).flush();
        SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
    }
    SherpaOnnxDestroyOfflineTts(engine);
}
