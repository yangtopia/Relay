#include "OnDevice.hpp"

// Local anonymous slots only. Slot order can change at every request.
// Frame centers are 495 + 270*i samples at 16 kHz (see the model metadata).
int main() try {
    std::ios::sync_with_stdio(false);
    Ort::Env env(ORT_LOGGING_LEVEL_ERROR,"relay-activity");
    Ort::Session net(env,"activity.onnx",options(2));
    auto name=net.GetInputNameAllocated(0,Ort::AllocatorWithDefaultOptions{});
    auto label=net.GetOutputNameAllocated(0,Ort::AllocatorWithDefaultOptions{});
    const char *input=name.get(),*output=label.get();
    std::vector<int16_t> pcm;
    while (request(pcm,160000)) {
        const int n=static_cast<int>(pcm.size());
        if (n<8000) return 1;
        std::vector<float> samples(n);
        vDSP_vflt16(pcm.data(),1,samples.data(),1,n);
        const float scale=1.f/32768;
        vDSP_vsmul(samples.data(),1,&scale,samples.data(),1,n);
        auto audio=tensor(samples.data(),{1,1,n});
        auto result=net.Run(Ort::RunOptions{nullptr},&input,&audio,1,&output,1);
        const auto &v=result[0];
        auto shape=v.GetTensorTypeAndShapeInfo().GetShape();
        if(shape.size()!=3 || shape[0]!=1 || shape[1]<1 || shape[1]>600 || shape[2]!=7) return 1;
        const uint32_t frames=static_cast<uint32_t>(shape[1]);
        auto raw=v.GetTensorData<float>();
        std::vector<float> probabilities(frames*7);
        for(uint32_t i=0;i<frames;i++) {
            auto p=raw+i*7;
            auto q=probabilities.data()+i*7;
            const float peak=*std::max_element(p,p+7);
            float sum=0;
            for(int k=0;k<7;k++) sum+=(q[k]=std::exp(p[k]-peak));
            if(!std::isfinite(sum) || sum<=0) return 1;
            for(int k=0;k<7;k++) q[k]/=sum;
        }
        std::cout.write(reinterpret_cast<const char*>(&frames),sizeof(frames));
        reply(probabilities.data(),probabilities.size());
    }
} catch(const std::exception &e) {
    std::cerr<<"Local speaker segmentation unavailable: "<<e.what()<<"\n";
    return 1;
}
