#include "OnDevice.hpp"
#include <string>

// Speech-only 16 kHz windows. Source order is not stable across windows.
// Match the overlapping context and normalize in the streaming client.
int main(int argc,char** argv) try {
    std::ios::sync_with_stdio(false);
    constexpr int n=48000;
    Ort::Env env(ORT_LOGGING_LEVEL_ERROR,"relay-split");
    Ort::Session net{nullptr};
    if (argc==2 && std::string(argv[1])=="--coreml") {
        try {
            auto opts=options(3);
            opts.AppendExecutionProvider("CoreML",{{"ModelFormat","MLProgram"},
                {"MLComputeUnits","ALL"},{"RequireStaticInputShapes","1"}});
            net=Ort::Session(env,"tasnet.onnx",opts);
        } catch (const Ort::Exception &) {
            // Keep unsupported models and devices on the CPU provider.
        }
    }
    if (!net) net=Ort::Session(env,"tasnet.onnx",options(3));
    std::vector<int16_t> pcm;
    std::vector<float> x(n);
    auto name=net.GetInputNameAllocated(0,Ort::AllocatorWithDefaultOptions{});
    auto label=net.GetOutputNameAllocated(0,Ort::AllocatorWithDefaultOptions{});
    const char *input=name.get(),*output=label.get();
    float ready=1;
    reply(&ready,1);
    while (request(pcm,n)) {
        if(pcm.size()!=n) return 1;
        vDSP_vflt16(pcm.data(),1,x.data(),1,n);
        float scale=1.f/32768;
        vDSP_vsmul(x.data(),1,&scale,x.data(),1,n);
        auto a=tensor(x.data(),{1,n});
        auto result=net.Run(Ort::RunOptions{nullptr},&input,&a,1,&output,1);
        auto &v=result[0];
        if(v.GetTensorTypeAndShapeInfo().GetElementCount()!=2*n) return 1;
        auto y=v.GetTensorData<float>();
        for(int i=0;i<2*n;i++) if(!std::isfinite(y[i])) return 1;
        reply(y,2*n);
    }
} catch (const std::exception &e) {
    std::cerr<<"Separation unavailable: "<<e.what()<<"\n";
    return 1;
}
