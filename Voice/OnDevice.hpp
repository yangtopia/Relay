#pragma once
#include <onnxruntime_cxx_api.h>
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <iostream>
#include <vector>

// Only one request at a time. Work stays in a separate process with no files,
// audio device access or network. Do not spin the CPU while the mic is idle.
inline Ort::SessionOptions options(int threads) {
    Ort::SessionOptions o;
    o.SetIntraOpNumThreads(threads);
    o.SetInterOpNumThreads(1);
    o.AddConfigEntry("session.intra_op.allow_spinning","0");
    o.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
    return o;
}
template<typename T>
Ort::Value tensor(T *p, std::initializer_list<int64_t> shape) {
    static auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator,OrtMemTypeDefault);
    size_t count=1;
    for (int64_t n : shape) count *= n;
    return Ort::Value::CreateTensor(memory,p,count,shape.begin(),shape.size());
}
inline bool request(std::vector<int16_t> &pcm, size_t maximum) {
    uint32_t size = 0;
    if (!std::cin.read(reinterpret_cast<char*>(&size),4) || !size || size>maximum) return false;
    pcm.resize(size);
    return bool(std::cin.read(reinterpret_cast<char*>(pcm.data()),2*size));
}
inline void reply(const float *values, size_t count) {
    std::cout.write(reinterpret_cast<const char*>(values),count*sizeof(float)).flush();
}
