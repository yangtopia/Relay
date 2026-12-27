"""Prequential test of the English partial-caption clock, one video per update."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import time

from prepare import companions

DIM = 5
FEATURES = ["word_fraction", "syllable_fraction", "internal_pauses", "start_offset", "end_offset"]
BOUNDS = [(-0.30, 0.80), (-0.30, 0.80), (-0.20, 0.35), (-0.30, 0.35), (-0.40, 0.25)]


def clip(x, a, b):
    return max(a, min(x, b))


def words(text):
    return re.findall(r"[a-z0-9]+", text.lower().replace("’", "").replace("'", ""))


def edits(a, b):
    row = list(range(len(b)+1))
    for i, x in enumerate(a):
        prev, row = row, [i+1]
        for j, y in enumerate(b):
            row.append(min(row[-1]+1, prev[j+1]+1, prev[j]+(x != y)))
    return row[-1]


def measure(points, weights):
    """Seconds. Quadratic near 0, linear past 350 ms to limit outlier influence."""
    loss = absolute = 0.
    grad = [0.]*DIM
    if not points:
        return None
    for p in points:
        x = p["x"]
        shift = sum(a*b for a, b in zip(x["delta"], weights))
        error = x["base"] + clip(shift, -x["limit"], x["limit"]) - p["y"]
        absolute += abs(error)
        slope = clip(error, -.35, .35)
        loss += slope * (error - .5*slope)
        if abs(shift) < x["limit"]:
            for i, d in enumerate(x["delta"]):
                grad[i] += slope*d
    return {"mae_ms": absolute*1000/len(points), "loss": loss/len(points),
            "gradient": [v/len(points) for v in grad]}


def combined(stats, weights):
    # Give equal weight to a video regardless of its length. Publisher times
    # and later Speech word timings are independent proxies, not human MOS.
    left = measure(stats["cues"], weights)
    right = measure(stats["clock"], weights)
    if not left:
        raise ValueError("No usable timed reference")
    if not right:
        return left
    return {k: (.6*left[k]+.4*right[k]) if k != "gradient" else
            [.6*a+.4*b for a, b in zip(left[k], right[k])] for k in left}


def step(stats, before, n):
    current = combined(stats, before)
    rate = .58 / (1+(n-1)/18)**.8
    # A bounded step only after scoring. Do not advance if the update fails
    # to reduce the current calibration loss. No future clip is consulted.
    for trial in range(18):
        candidate = [clip(w-clip(rate*g, -.08, .08), *b)
                     for w, g, b in zip(before, current["gradient"], BOUNDS)]
        after = combined(stats, candidate)
        if after["loss"] < current["loss"]-1e-12:
            return current, candidate, after
        rate *= .5
    raise ValueError("No improving step available")


def assess(m, wav, before, n, exe, pace):
    assert hashlib.sha256(wav.read_bytes()).hexdigest() == m["hash"]
    reference = [{"text": t, "end": end-m["t"]} for start, end, t in m["cues"]]
    partner = companions()[m["id"]]
    other = wav.parent/(partner["video"]+".pcm")
    if hashlib.sha256(other.read_bytes()).hexdigest() != partner["pcm_sha256"]:
        raise ValueError("Paired speech sample changed")
    request = {"weights": before, "pace": pace, "cues": reference, "peer":str(other)}
    proc = subprocess.run([exe, str(wav)], input=json.dumps(request), capture_output=True,
                          text=True, timeout=125)
    if proc.returncode:
        raise RuntimeError(proc.stderr[:900])
    stats = json.loads(proc.stdout)
    if not stats["raw"] or not stats["original"] or not stats["count"]:
        raise ValueError("No caption result. Inspect input before continuing.")
    for p in stats["cues"]+stats["clock"]:
        x = p["x"]
        pred = x["base"]+clip(sum(a*b for a,b in zip(x["delta"],before)), -x["limit"],x["limit"])
        assert abs(pred-p["prediction"]) < 1e-7
    all_words = words(" ".join(c["text"] for c in reference))
    transcript = words(" ".join(stats["original"]))
    raw = words(" ".join(stats["raw"]))
    zero = [0.]*DIM
    previous = combined(stats, zero)
    current, next_weights, after = step(stats, before, n)
    change = max(range(DIM),key=lambda i:abs(before[i]-next_weights[i]))
    report = dict(round=n,video=m["id"],course=m["course"],start=m["t"],seconds=m["duration"],
                  captions=stats["count"],korean=stats["korean"],gaps=stats["gaps"],
                  revisions=stats["revisions"],fallback_calls=stats["estimates"],
                  ref_words=len(all_words),edits=edits(all_words,transcript),
                  asr_edits=edits(all_words,raw),caption_vs_asr=edits(raw,transcript),
                  original_ms=previous["mae_ms"],unseen_ms=current["mae_ms"],
                  before_loss=current["loss"],after_loss=after["loss"],fit_ms=after["mae_ms"],
                  adjusted=FEATURES[change],before=before,after=next_weights)
    for key in ["turnChecks","earlyEnds","boundaries","frames","faceFrames","multiFrames","speakerFrames","voiceChecks","voiceMatches"]:
        report[key] = stats[key]
    for key in ["cues","clock"]:
        pts = stats[key]
        report[key] = len(pts)
        if pts:
            report[key+"_original_ms"] = measure(pts,zero)["mae_ms"]
            report[key+"_unseen_ms"] = measure(pts,before)["mae_ms"]
    report["partner"] = partner["video"]
    for key in ["mixBlocks","soloBlocks","gainDB","splitMS"]:
        report[key] = stats[key]
    report["finished"] = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds")
    # For local diagnostic comparisons only. No text, media or word sequences.
    features = {k:stats[k] for k in ["cues","clock"]}
    return report, features


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", type=Path)
    parser.add_argument("--count",type=int,default=100)
    parser.add_argument("--pace",type=float,default=4.)
    parser.add_argument("--wait",action="store_true")
    args = parser.parse_args()
    folder = args.folder
    exe = Path(__file__).resolve().parents[2]/"build/Measure"
    journal = folder/"rounds.jsonl"
    records = [json.loads(x) for x in journal.read_text().splitlines()] if journal.exists() else []
    (folder/"points").mkdir(exist_ok=True)
    while len(records) < args.count:
        manifest = json.loads((folder/"manifest.json").read_text())
        if len(manifest) <= len(records) and args.wait:
            time.sleep(3)
            continue
        n = len(records)+1
        m = manifest[n-1]
        if len({r["video"] for r in records} | {m["id"]}) != n:
            raise ValueError("Duplicate video")
        if len({r["hash"] for r in manifest[:n]}) != n:
            raise ValueError("Duplicate PCM")
        before = records[-1]["after"] if records else [0.]*DIM
        print("begin",n,m["id"],flush=True)
        report, points = assess(m,folder/"samples"/(m["id"]+".pcm"),before,n,exe,args.pace)
        (folder/"points"/f"{n:03d}.json").write_text(json.dumps(points))
        with journal.open("a") as out:
            print(json.dumps(report,separators=(",",":")),file=out)
            out.flush()
            os.fsync(out.fileno())
        records.append(report)
        print(f"done {n:3} {report['korean']}/{report['captions']} ko |"
              f" words {report['edits']}/{report['ref_words']} | timing"
              f" {report['original_ms']:.0f}->{report['unseen_ms']:.0f} ms"
              f" | {report['adjusted']} loss {report['before_loss']:.6f}->{report['after_loss']:.6f}",
              flush=True)


if __name__ == "__main__":
    main()
