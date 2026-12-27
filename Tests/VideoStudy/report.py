"""Audit the sequential journal, export metrics and score a frozen clock."""
import argparse
import csv
import json
from pathlib import Path
from random import Random
from statistics import mean
from evaluate import combined, measure, step, DIM


def audit(rows, sources):
    prev = [0.]*DIM
    unique = set()
    hashes = set()
    pages = set()
    for i,r in enumerate(rows):
        source = sources[i]
        assert r["round"] == i+1 and r["before"] == prev
        assert r["video"] == source["id"] and r["video"] not in unique
        assert source["hash"] not in hashes and source["page"] not in pages
        assert i == 0 or r["finished"] > rows[i-1]["finished"]
        assert r["after_loss"] < r["before_loss"] and r["after"] != prev
        prev = r["after"]
        unique.add(r["video"])
        hashes.add(source["hash"])
        pages.add(source["page"])


def interval(rows, old, new):
    # Repeated speakers and courses are not independent observations.
    groups = {}
    for r in rows:
        groups.setdefault(r["course"], []).append(r[old]-r[new])
    rand = Random(42782)
    group_totals = [(sum(g),len(g)) for g in groups.values()]
    stats = []
    for _ in range(5000):
        draw = rand.choices(group_totals,k=len(groups))
        stats.append(sum(x for x,n in draw)/sum(n for x,n in draw))
    stats.sort()
    return [round(stats[i],2) for i in [125,4874]]


def report(rows, key):
    for prefix in ["", "cues_", "clock_"]:
        old, new = prefix+"original_ms", prefix+key+"_ms"
        usable = [r for r in rows if new in r]
        if not usable:
            continue
        print(prefix+key,round(mean(r[old] for r in usable),2),
              round(mean(r[new] for r in usable),2),
              "95% interval of reduction",interval(usable,old,new),
              "lower",sum(r[old]>r[new] for r in usable),"/",len(usable))


def export(folder, dest):
    rows = [json.loads(line) for line in (folder/"rounds.jsonl").read_text().splitlines()]
    sources = json.loads((folder/"manifest.json").read_text())
    audit(rows,sources)
    for index, row in enumerate(rows):
        source = sources[index]
        row["page"] = source["page"]
        row["youtube"] = "https://www.youtube.com/watch?v="+row["video"]+"&t="+str(int(row["start"]))+"s"
        row["pcm_sha256"] = source["hash"]
        points = json.loads((folder/"points"/f"{index+1:03d}.json").read_text())
        _, calculated, _ = step(points,row["before"],row["round"])
        assert len(row["after"]) == DIM and all(
            abs(a-b) < 1e-9 for a,b in zip(calculated,row["after"]))
        for key in ["before","after"]:
            check = combined(points,row[key])["loss"]
            assert abs(check-row[key+"_loss"]) < 1e-9
        if index >= 70:
            frozen = rows[69]["after"]
            row["frozen_ms"] = combined(points,frozen)["mae_ms"]
            for name in ["cues","clock"]:
                if points[name]:
                    row[name+"_frozen_ms"] = measure(points[name],frozen)["mae_ms"]
    columns = ["round","video","youtube","page","course","start","seconds","captions",
               "korean","gaps","revisions","fallback_calls","ref_words","asr_edits",
               "edits","caption_vs_asr","cues","clock","original_ms","unseen_ms",
               "cues_original_ms","cues_unseen_ms","clock_original_ms","clock_unseen_ms",
               "before_loss","after_loss","fit_ms","adjusted","before","after",
               "frozen_ms","cues_frozen_ms","clock_frozen_ms","finished","pcm_sha256","turnChecks","earlyEnds","boundaries","frames","faceFrames","multiFrames","speakerFrames","voiceChecks","voiceMatches","partner","mixBlocks","soloBlocks","gainDB","splitMS"]
    with dest.open("w",newline="",encoding="utf-8") as out:
        writer = csv.DictWriter(out,fieldnames=columns,lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
    print("rounds",len(rows),"courses",len({r["course"] for r in rows}))
    sums = {name:sum(r[name] for r in rows) for name in
            ["seconds","captions","korean","gaps","revisions","fallback_calls","ref_words",
             "asr_edits","edits","caption_vs_asr","cues","clock"]}
    print("totals",sums)
    print("raw ASR and caption WER",*[round(sums[k]/sums["ref_words"]*100,2) for k in ["asr_edits","edits"]])
    print("differences",[(r["round"],r["caption_vs_asr"]) for r in rows if r["caption_vs_asr"]])
    print("training loss",*[round(mean(r[k] for r in rows),6) for k in ["before_loss","after_loss"]])
    print("improved local MAE",sum(r["fit_ms"]<r["unseen_ms"] for r in rows))
    report(rows,"unseen")
    if len(rows)>70:
        report(rows[70:],"frozen")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("folder", type=Path)
    p.add_argument("output", type=Path)
    args = p.parse_args()
    export(args.folder,args.output)
