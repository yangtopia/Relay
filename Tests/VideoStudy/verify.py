"""Check a 100-round study against the published reference, never modify it."""
import csv
import json
from pathlib import Path
from statistics import mean, median
import sys


def check(condition, reason):
    if not condition:
        raise ValueError(reason)


def read(path):
    with Path(path).open(encoding="utf-8",newline="") as file:
        return list(csv.DictReader(file))


def verify(path):
    base = read(Path(__file__).resolve().parents[2]/"docs"/"youtube-100.csv")
    rows = read(path)
    check(len(rows) == len(base) == 100,"incomplete study")
    check(len({r["video"] for r in rows}) == len({r["pcm_sha256"] for r in rows}) == 100,
          "duplicate sample")
    before = [0.0]*5
    for row, old in zip(rows,base):
        for key in ["round","video","page","start","seconds","pcm_sha256"]:
            check(row[key] == old[key],"sample changed in round "+old["round"])
        check(int(row["captions"]) > 0 and int(row["gaps"]) == 0,"empty caption or gap")
        check(int(row["caption_vs_asr"]) == 0,"review caption edits in round "+row["round"])
        check(json.loads(row["before"]) == before,"non-sequential update")
        check(float(row["after_loss"]) < float(row["before_loss"]),"no improvement")
        before = json.loads(row["after"])
        if "frames" in row:
            check(int(row["frames"]) == 40,"missing video frames")
        check(0 <= int(row["earlyEnds"]) <= int(row["boundaries"]),"invalid endpoint count")
    def total(key):
        return sum(int(r[key]) for r in rows)
    check(total("edits") <= sum(int(r["edits"]) for r in base),"review word error regression")
    check(total("turnChecks") > 0 and total("earlyEnds") > 0,"no endpoint predictions")
    check(mean(float(r["frozen_ms"]) for r in rows[70:]) <
          mean(float(r["original_ms"]) for r in rows[70:]),"frozen clock regressed")
    if "frames" in rows[0]:
        check(total("frames")==4000 and total("faceFrames")>0 and total("speakerFrames")>0,"vision unavailable")
        check(total("voiceChecks")>0,"speaker embedding unavailable")
    if "partner" in rows[0]:
        import math
        courses = {row["video"]:row["course"] for row in rows}
        check(set(row["partner"] for row in rows) == set(courses),"missing comparison")
        check(all(row["course"] != courses[row["partner"]] for row in rows),"same-course mix")
        from prepare import companions
        mapping = companions()
        for row in rows:
            check(mapping[row["video"]]["video"] == row["partner"], "changed mixture")
            check(all(0 <= int(row[k]) <= 2 for k in ("mixBlocks","soloBlocks")), "invalid block count")
        gains = [float(row["gainDB"]) for row in rows]
        times = [float(row["splitMS"]) for row in rows]
        check(all(math.isfinite(x) for x in gains+times),"invalid separation result")
        check(median(gains)>0 and median(times)<2500,"review separation quality or speed")
        check(total("mixBlocks") > total("soloBlocks"),"control split as often as mixture")
        print("split blocks",total("mixBlocks"),"controls",total("soloBlocks"))
        print("gain dB mean / median / positive",mean(gains),median(gains),sum(g>0 for g in gains))
        print("ms median / p95",median(times),sorted(times)[94])
    print("PASS 100 unique reference clips, ordered updates, source alignment and frozen timing")
    for k in ["captions","korean","gaps","edits","asr_edits","turnChecks","earlyEnds","boundaries",
              "frames","faceFrames","multiFrames","speakerFrames","voiceChecks","voiceMatches"]:
        if k in rows[0]:
            print(k,total(k))


if __name__ == "__main__":
    verify(sys.argv[1])
