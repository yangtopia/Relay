#include "OnDevice.hpp"

// Whisper-compatible 80-bin log-mel features. The turn model expects the
// end of the utterance at the right edge of an eight-second window.
struct Features {
    static constexpr int W=400, B=201, F=800, N=128000, M=80;
    std::vector<float> basis, filters;
    Features(): basis(2*B*W), filters(M*B) {
        for (int k=0;k<B;k++) for (int j=0;j<W;j++) {
            double a=2*M_PI*j/W, h=.5-.5*cos(a);
            basis[k*W+j]=h*cos(k*a);
            basis[(k+B)*W+j]=h*sin(k*a);
        }
        auto hz=[](int i) {
            double m=(15+27*log(8.)/log(6.4))*i/(M+1);
            return m<15 ? m*200/3 : 1000*exp((m-15)*log(6.4)/27);
        };
        for (int i=0;i<M;i++) {
            double l=hz(i), c=hz(i+1), r=hz(i+2);
            for (int k=0;k<B;k++) {
                double f=40.*k;
                filters[i*B+k]=std::max(0.,std::min((f-l)/(c-l),(r-f)/(r-c)))*2/(r-l);
            }
        }
    }
    std::vector<float> extract(const std::vector<float>& ring, size_t cursor) {
        std::vector<float> x(N), frames(F*W), dft(2*B*F), mel(M*F);
        for (int i=0;i<N;i++) x[i]=ring[(cursor+i)%N];
        float mean=0, square=0;
        vDSP_meanv(x.data(),1,&mean,N);
        for (float& v:x) v-=mean;
        vDSP_measqv(x.data(),1,&square,N);
        float inv=1.f/std::sqrt(square+1e-7f);
        for (int t=0;t<F;t++) for (int j=0;j<W;j++) {
            int k=std::abs(160*t+j-W/2);
            frames[t*W+j]=x[k<N?k:2*N-2-k]*inv;
        }
        cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,2*B,F,W,1,basis.data(),W,
                    frames.data(),W,0,dft.data(),F);
        for (int i=0;i<B*F;i++)
            dft[i]=dft[i]*dft[i]+dft[i+B*F]*dft[i+B*F];
        cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasNoTrans,M,F,B,1,filters.data(),B,
                    dft.data(),F,0,mel.data(),F);
        float peak=-10;
        for (auto &v:mel) { v=log10f(std::max(v,1e-10f)); peak=std::max(peak,v); }
        for (auto &v:mel) v=(std::max(peak-8,v)+4)/4;
        return mel;
    }
};

struct Turns {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR,"turns"};
    Ort::Session vad{env,"silero.onnx",options(1)}, turn{env,"smart-turn.onnx",options(2)};
    Features extractor;
    std::vector<float> ring=std::vector<float>(Features::N);
    std::array<float,576> input{};
    std::array<float,256> state{};
    size_t cursor=0;
    int pos=64, voiced=0, quiet=0;
    float completion=-1, activity=0;
    float speech() {
        auto a=tensor(input.data(),{1,576});
        auto b=tensor(state.data(),{2,1,128});
        int64_t rate=16000;
        Ort::Value values[]={std::move(a),std::move(b),tensor(&rate,{})};
        const char *names[]={"input","state","sr"}, *results[]={"output","stateN"};
        auto out=vad.Run(Ort::RunOptions{nullptr},names,values,vad.GetInputCount(),results,2);
        std::copy_n(out[1].GetTensorData<float>(),256,state.data());
        return *out[0].GetTensorData<float>();
    }
    float predict() {
        auto mel=extractor.extract(ring,cursor);
        auto in=tensor(mel.data(),{1,80,800});
        const char *name="input_features";
        auto label=turn.GetOutputNameAllocated(0,Ort::AllocatorWithDefaultOptions{});
        const char *result=label.get();
        return *turn.Run(Ort::RunOptions{nullptr},&name,&in,1,&result,1)[0].GetTensorData<float>();
    }
    void append(int16_t sample) {
        input[pos++]=ring[cursor]=sample/32768.f;
        cursor=(cursor+1)%ring.size();
        if (pos < 576) return;
        pos=64;
        activity=speech();
        std::copy_n(input.data()+512,64,input.data());
        // A transient click is not a sentence. Score once per pause, then
        // invalidate the opinion immediately when speech resumes.
        if (activity >= .42f) {
            quiet=0; completion=-1; voiced=std::min(voiced+1,250);
        } else {
            quiet=std::min(quiet+1,100);
            if (quiet==4 && voiced>=21 && activity<.25f) completion=predict();
            if (quiet>=15) { voiced=0; completion=-1; }
        }
    }
};

int main() try {
    std::ios::sync_with_stdio(false);
    Turns model;
    std::vector<int16_t> pcm;
    while (request(pcm,48000)) {
        for (auto s:pcm) model.append(s);
        float values[]={model.activity,model.completion};
        reply(values,2);
    }
} catch (const std::exception &e) {
    std::cerr<<"Turn detector unavailable: "<<e.what()<<"\n";
    return 1;
}
