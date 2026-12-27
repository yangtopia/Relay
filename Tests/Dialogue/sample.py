"""Select multi-turn, overlapping VoxConverse conversations from v0.3 RTTM."""
import collections
import csv
import hashlib
import os
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
BUILD = Path(os.environ.get('RELAY_DIALOGUE_DIR', ROOT / 'build' / 'dialogue'))
REF = ROOT / 'build' / 'rttm'
PIN = "24bf60be297701cd7e4ef18550c6d390c1b87365"
MANIFEST = ROOT / 'docs' / 'dialogue' / 'samples.csv'
STEP = 250   # centiseconds
LENGTH = 12 * STEP


def reference(subset, name):
    intervals = []
    for line in (REF / subset / (name + '.rttm')).read_text().splitlines():
        key = line.split()
        if not key or key[0] != 'SPEAKER':
            continue
        start, length = float(key[3]), float(key[4])
        intervals.append((round(start*100), round((start+length)*100), key[7]))
    names = sorted({s for _,_,s in intervals})
    active = np.zeros((max(b for _,b,_ in intervals), len(names)), dtype=bool)
    for a,b,s in intervals:
        active[a:b,names.index(s)] = True
    return active


def runs(values):
    indices = np.flatnonzero(np.r_[True, values[1:] != values[:-1], True])
    for a,b in zip(indices,indices[1:]):
        yield int(a), int(b), int(values[a])


def window(subset, name):
    ref = reference(subset, name)
    count = ref.sum(1)
    single = np.where(count==1, ref.argmax(1), -1)
    clean = {}
    for a,b,k in runs(single):
        if k >= 0 and b-a >= STEP+20 and (k not in clean or b-a > clean[k][0]):
            clean[k] = (b-a, (a+b-STEP)//2)
    if len(clean) < 2:
        return
    totals = np.r_[0, np.cumsum(count>=2)]
    options = []
    for start in range(0,len(ref)-LENGTH+1,STEP):
        end = start+LENGTH
        overlap = int(totals[end]-totals[start])
        if overlap < 120:
            continue
        main = []
        for a,b,k in runs(single[start:end]):
            if k >= 0 and b-a>=35 and (not main or main[-1]!=k):
                main.append(k)
        hist = collections.Counter(main)
        if len(main)<5 or sum(n>=2 for n in hist.values())<2:
            continue
        seconds = collections.Counter(single[start:end].tolist())
        leads = [k for k,n in seconds.most_common() if k in clean and n>=240 and hist[k]>=2]
        if len(leads)<2 or (count[start:end]==1).sum()<1300:
            continue
        # Avoid optimizing the selection on any model's output.
        score = min(overlap,600) + 22*min(10,len(main)) + 26*min(4,len(hist))
        options.append((score, -start, len(main)-1, overlap, len(hist), leads[:2]))
    if not options:
        return
    _,neg,changes,overlap,voices,(a,b) = max(options)
    return dict(subset=subset,clip=name,start_cs=-neg,changes=changes,voices=voices,
                overlap_cs=overlap,clean_a_cs=clean[a][1],clean_b_cs=clean[b][1])


def candidates(subset):
    names = [p.stem for p in (REF/subset).glob("*.rttm")]
    for name in sorted(names,key=lambda s: hashlib.sha256(('Relay/dialogue/v1/'+s).encode()).digest()):
        row = window(subset,name)
        if row:
            yield row


if __name__=='__main__':
    BUILD.mkdir(parents=True,exist_ok=True)
    records = [r for subset in ['dev','test'] for r in candidates(subset)]
    print(collections.Counter(r['subset'] for r in records))
    with (BUILD/'candidates.csv').open('w',newline='') as f:
        out = csv.DictWriter(f, list(records[0]),lineterminator='\n')
        out.writeheader()
        out.writerows(records)
