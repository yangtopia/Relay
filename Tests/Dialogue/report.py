"""Join anonymous model outputs with reference labels only after the replay."""
import csv
import json
from pathlib import Path
import sys

import numpy as np

from judge import Judge
from sample import BUILD, MANIFEST, reference
from score import attribution, measure


def caption_score(row,folder):
    name=row["clip"]
    file="cues-"+name+".json"
    events=json.loads((BUILD/"timing"/file).read_text())
    predicted=json.loads((folder/file).read_text())
    if len(predicted)!=len(events):
        raise ValueError("missing caption decisions")
    ref=reference(row['subset'],name)
    start=int(row['start_cs'])
    actual, answer=[], []
    for (a,b,final),id_ in zip(events,predicted):
        if not final or b-a<10400:
            continue
        last=start+round(b/160)
        block=ref[last-50:last]
        clean=(block & (block.sum(1)==1)[:,None]).sum(0)
        if clean.max()>=35:
            actual.append(1+clean.argmax())
            answer.append(id_)
    result=dict(cues=len(events),cueScored=len(actual),cueCorrect=0,cueUnknown=0)
    if actual:
        stats=attribution(np.asarray(actual),answer)
        result.update(cueCorrect=stats["correct"],cueUnknown=stats["unknown"])
    return result


def main():
    with MANIFEST.open() as f:
        items=list(csv.DictReader(f))
    if len({r['clip'] for r in items})!=100:
        raise ValueError("expected one hundred conversations")
    out=Path(sys.argv[1])
    out.mkdir(parents=True,exist_ok=True)
    judge=Judge()
    try:
        for version,side in [('v1.0.0','old'),('v1.0.1','final')]:
            directory=BUILD/side
            rows=[]
            for r in items:
                results=measure(r,directory)
                results.update(caption_score(r,directory))
                results.update(judge.evaluate(r,directory))
                rows.append(results)
                if len(rows)%20==0:
                    print(version,len(rows),flush=True)
            with (out/(version+'.csv')).open('w',newline='') as f:
                w=csv.DictWriter(f,list(rows[0]),lineterminator='\n')
                w.writeheader()
                w.writerows(rows)
    finally:
        judge.stop()


if __name__=="__main__":
    main()
