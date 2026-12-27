"""Secondary outcome using WeSpeaker ResNet34-LM, never linked into Relay."""
import hashlib
import json
import struct
import subprocess
import numpy as np
from sample import ROOT, BUILD, STEP, reference
from score import MIN_OVERLAP

MODEL = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/wespeaker_en_voxceleb_resnet34_LM.onnx'
DIGEST = 'ce2c5db3fb2c438f1d58de35577c951bc27ea0d41ef74968de4a480a1a59e39b'


class Judge:
    def __init__(self):
        # Use the standard feature-extractor executable with the *working
        # directory* pointed to an independent, evaluation-only model.
        home = ROOT/'build'/'judge'/'Resources'
        home.mkdir(parents=True,exist_ok=True)
        file = home/'speaker-campplus.onnx'
        if not file.exists():
            tmp = file.with_suffix('.partial')
            subprocess.run(['curl','-fsSL','--retry','3',MODEL,'-o',str(tmp)],check=True)
            if hashlib.sha256(tmp.read_bytes()).hexdigest()!=DIGEST:
                raise ValueError('unexpected evaluation model')
            tmp.replace(file)
        if hashlib.sha256(file.read_bytes()).hexdigest()!=DIGEST:
            raise ValueError('unexpected evaluation model')
        self.worker = subprocess.Popen([str(ROOT/'build/VoiceKit/MacOS/SpeakerID')],cwd=home,
                                       stdin=subprocess.PIPE,stdout=subprocess.PIPE)

    def stop(self):
        self.worker.stdin.close()
        if self.worker.wait(timeout=8)!=0:
            raise RuntimeError('evaluation worker failed')

    def embed(self,pcm):
        self.worker.stdin.write(struct.pack('<I',len(pcm))+pcm.tobytes())
        self.worker.stdin.flush()
        size=struct.unpack('<I',self.worker.stdout.read(4))[0]
        if size!=256:
            raise ValueError('unexpected embedding dimension')
        v=np.frombuffer(self.worker.stdout.read(size*4),'<f4')
        if len(v)!=size or not np.isfinite(v).all():
            raise ValueError('missing embedding')
        return v/max(1.e-8,np.linalg.norm(v))

    def evaluate(self,row,out):
        name=row['clip']
        ref=reference(row['subset'],name)
        starts=[int(row[k]) for k in ('clean_a_cs','clean_b_cs')]
        a,b=[int(ref[t].argmax()) for t in starts]
        assert a!=b and all(ref[t:t+STEP,k].all() and ref[t:t+STEP].sum()==STEP
                            for t,k in zip(starts,(a,b)))
        audio=np.fromfile(BUILD/'pcm'/(name+'.pcm'),'<i2')
        enroll=None
        output=np.fromfile(out/(name+'.pcm'),'<i2').reshape(12,2,-1)
        assert output.shape==(12,2,40000)
        stats=json.loads((out/(name+'.json')).read_text())
        trials=split=matches=0
        for i,opened in enumerate(stats['split']):
            start=int(row['start_cs'])+i*STEP
            block=ref[start:start+STEP]
            if (block[:,a] & block[:,b]).sum()<MIN_OVERLAP:
                continue
            # A reference must not share samples with the evaluated block
            # or the half-second audio context of the separator.
            if any(t<start+STEP and t+STEP>start-50 for t in starts):
                continue
            trials+=1
            if not opened:
                continue
            split+=1
            if enroll is None:
                enroll=np.stack([self.embed(x) for x in audio[480000:].reshape(2,-1)])
            scores=np.stack([self.embed(x) for x in output[i]])@enroll.T
            # Report coverage, not word accuracy or an identification score.
            # Both outputs must prefer *different* references with a margin.
            if (scores[0,0]-scores[0,1])*(scores[1,0]-scores[1,1])<0 and \
               np.min(np.abs(scores[:,0]-scores[:,1]))>=0.03 and scores.max(1).min()>=0.18:
                matches+=1
        return dict(pairTrials=trials,pairSplit=split,pairMatch=matches)
