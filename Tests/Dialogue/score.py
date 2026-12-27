"""Score blind predictions. No model sees the RTTM or the label permutation."""
import csv
import hashlib
import json
import numpy as np
from scipy.optimize import linear_sum_assignment
from sample import MANIFEST, BUILD, STEP, LENGTH, reference

MIN_OVERLAP = 24


def annotation(row):
    ref=reference(row['subset'],row['clip'])
    offset=int(row['start_cs'])
    active=ref[offset:offset+LENGTH]
    count=active.sum(1)
    overlap=(count>=2).reshape(-1,STEP).sum(axis=1)
    # Score the newest half-second when one speaker owns >=350ms of it
    # without crosstalk. A missing prediction still counts against accuracy.
    by_id=(active & (count==1)[:,None]).reshape(60,50,-1).sum(1)
    target=np.where(by_id.max(1)>=35,1+by_id.argmax(1),0)
    return target,overlap


def attribution(target,track):
    track=np.array(track,dtype=int)
    ix=np.flatnonzero(target)
    actual,pred=target[ix],track[ix]
    cross=np.zeros((1+actual.max(),1+pred.max()),dtype=int)
    np.add.at(cross,(actual,pred),1)
    weights=cross[1:,1:]
    match=linear_sum_assignment(weights,maximize=True)
    correct=int(weights[match].sum())
    # Compare changes across nearby scorable bins. An abstention is not
    # evidence of a change. Count the skipped labels separately.
    close=np.diff(ix)<=3
    change=(np.diff(actual)!=0) & close
    switched=(np.diff(pred)!=0) & close & (pred[:-1]>0) & (pred[1:]>0)
    return dict(scored=len(ix),correct=correct,unknown=int(sum(pred==0)),
                assigned=len(set(track)-{0}),switchRef=int(change.sum()),
                switchHit=int((change & switched).sum()),switchOut=int(switched.sum()))


def measure(row,out):
    name=row['clip']
    path=out/(name+'.json')
    stats=json.loads(path.read_text())
    assert len(stats['track'])==60 and len(stats['split'])==len(stats['blockMS'])==12
    assert all(0<=i<=32 for i in stats["track"]) and np.isfinite(stats["gainDB"])
    assert hashlib.sha256((BUILD/'pcm'/(name+'.pcm')).read_bytes()).hexdigest()==row['sha256']
    target,overlap=annotation(row)
    result=dict(subset=row['subset'],clip=name,**attribution(target,stats['track']))
    actual=overlap>=MIN_OVERLAP
    pred=np.array(stats['split'],dtype=bool)
    result.update(positive=int(actual.sum()),hit=int(sum(actual & pred)),false=int(sum(~actual & pred)),
                  silentRef=int(sum(overlap==0)),falseClean=int(sum((overlap==0)&pred)),
                  overlapCS=int(overlap.sum()),coveredCS=int(overlap[pred].sum()),
                  controlSplit=int(stats['probe']),gainDB=round(stats['gainDB'],4),
                  medianMS=round(float(np.median(stats['blockMS'])),2))
    return result
