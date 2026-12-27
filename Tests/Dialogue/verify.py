"""Audit published totals without downloading media or requiring ML libraries."""
import csv
import json
import math
from pathlib import Path
import random
import statistics
import sys

DOC = Path(__file__).resolve().parents[2] / 'docs' / 'dialogue'


def read(path):
    with path.open() as f:
        return list(csv.DictReader(f))


def require(ok,message):
    if not ok:
        raise ValueError(message)


def pairs(folder):
    manifest=read(DOC/'samples.csv')
    a,b=(read(folder/n) for n in ('v1.0.0.csv','v1.0.1.csv'))
    require(len(manifest)==len(a)==len(b)==100,'incomplete run')
    require(len({r['clip'] for r in manifest})==len({r['sha256'] for r in manifest})==100,
            'duplicate input')
    for meta,x,y in zip(manifest,a,b):
        for k in ['clip','subset']:
            require(x[k]==y[k]==meta[k],'sample order changed')
        require(int(meta['changes'])>=4 and int(meta['voices'])>=2 and int(meta['overlap_cs'])>=120,
                'expected sustained conversation')
        require(int(meta['overlap_cs'])==int(x['overlapCS']),'reference overlap mismatch')
        for k in ['scored','positive','silentRef','overlapCS','pairTrials','switchRef','cues','cueScored']:
            require(x[k]==y[k],'different inputs between versions')
        for r in (x,y):
            n={k:int(v) for k,v in r.items() if k not in ['clip','subset','gainDB','medianMS']}
            require(min(n.values())>=0 and math.isfinite(float(r['gainDB'])) and
                    0<float(r['medianMS'])<2500,'invalid sample')
            require(n['correct']+n['unknown']<=n['scored']<=60,'bad assignment count')
            require(n['cueCorrect']+n['cueUnknown']<=n['cueScored']<=n['cues'],'bad cue count')
            require(n['switchHit']<=min(n['switchRef'],n['switchOut']),'bad switch count')
            require(n['hit']<=n['positive']<=12-n['false'],'bad overlap count')
            require(n['falseClean']<=min(n['false'],n['silentRef']),'bad false alarm count')
            require(n['pairMatch']<=n['pairSplit']<=n['pairTrials']<=n['positive'],'bad match count')
            require(n['coveredCS']<=n['overlapCS']<=3000 and n['controlSplit']<=1,'bad coverage')
    return a,b


def figures(rows):
    sums={k:sum(float(r[k]) for r in rows) for k in rows[0] if k not in ['clip','subset']}
    def pct(num,den):
        return round(100*num/den,2) if den else None
    n=len(rows)
    t=sums['hit']
    pos=sums['positive']
    pred=t+sums['false']
    return dict(clips=n, ids=round(sums['assigned']/n,3),
                labels=pct(sums['correct'],sums['scored']),unknown=pct(sums['unknown'],sums['scored']),
                switches=pct(2*sums['switchHit'],sums['switchRef']+sums['switchOut']),
                captions=pct(sums['cueCorrect'],sums['cueScored']),
                precision=pct(t,pred),recall=pct(t,pos),overlapF1=pct(2*t,pos+pred),
                coverage=pct(sums['coveredCS'],sums['overlapCS']),
                both=pct(sums['pairMatch'],sums['pairTrials']),
                control=round(statistics.median(float(r['gainDB']) for r in rows),2),
                median_ms=round(statistics.median(float(r['medianMS']) for r in rows),1)),sums


def bootstrap(a,b):
    # Paired resampling of whole clips. Frames within one clip are dependent.
    import numpy as np
    indices=np.random.default_rng(101).integers(len(a),size=(10000,len(a)))
    def sample(rows):
        def totals(key):
            return np.asarray([int(r[key]) for r in rows])[indices].sum(axis=1)
        return dict(labels=totals('correct')/totals('scored'),
                    switches=2*totals('switchHit')/(totals('switchRef')+totals('switchOut')),
                    captions=totals('cueCorrect')/totals('cueScored'),
                    overlapF1=2*totals('hit')/(totals('positive')+totals('hit')+totals('false')),
                    both=totals('pairMatch')/totals('pairTrials'))
    x,y=sample(a),sample(b)
    for key in x:
        print(key,'95% paired interval (pp)',np.percentile((y[key]-x[key])*100,[2.5,97.5]).round(2))


def timing(output=None):
    rows=read(DOC/'v1.0.0.csv')
    saved=(DOC/'timing.jsonl').read_text().splitlines()
    require(len(saved)==len(rows)==100, 'missing cues')
    for row,line in zip(rows,saved):
        data=json.loads(line)
        events=data['events']
        name=row['clip']
        require(len(name)==5 and name.isalpha() and data['clip']==name,'invalid timing ID')
        require(len(events)==int(row['cues']),'missing cue')
        require(all(0<=a<b<=480000 and flag in (0,1) for a,b,flag in events),'invalid cue')
        if output is not None:
            (output/('cues-'+name+'.json')).write_text(json.dumps(events,separators=(',',':')))


def main():
    if sys.argv[1:2]==['--restore-timing']:
        timing(Path(sys.argv[2]))
        return
    timing()
    location=Path(sys.argv[1]) if len(sys.argv)>1 else DOC
    before,after=pairs(location)
    for subset,size in [('dev',40),('test',60),('all',100)]:
        for version,values in [('1.0.0',before),('1.0.1',after)]:
            rows=[r for r in values if subset in ['all',r['subset']]]
            require(len(rows)==size,'incorrect split')
            metrics,counts=figures(rows)
            print(subset,version,metrics)
            if '--counts' in sys.argv:
                print({k:int(v) for k,v in counts.items() if k not in ['gainDB','medianMS']})
    if '--counts' in sys.argv:
        metadata=read(DOC/'samples.csv')
        for count in [2,3]:
            for version,values in [('1.0.0',before),('1.0.1',after)]:
                group=[v for r,v in zip(metadata,values)
                       if r['subset']=='test' and min(3,int(r['voices']))==count]
                print('test', '2 speakers' if count==2 else '3+ speakers', version, figures(group)[0])
    if '--bootstrap' in sys.argv:
        bootstrap(*[[r for r in values if r['subset']=='test'] for values in (before,after)])


if __name__=='__main__':
    main()
