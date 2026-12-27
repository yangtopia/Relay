"""Restore the published sample from MIT OCW. Audio stays in build/."""
import argparse
import csv
from hashlib import sha256
from html import unescape
import json
from pathlib import Path
import re
import subprocess
from urllib.parse import urljoin, urlparse
from urllib.request import urlopen


def seconds(timestamp):
    h, m, s = timestamp.replace(",", ".").split(":")
    return int(h)*3600+int(m)*60+float(s)


def cues(vtt):
    for chunk in re.split(r"\n\s*\n", vtt.replace("\r","")):
        stamp = r"(\d+:\d\d:\d\d[.,]\d+)"
        m = re.search(stamp+r"\s+-->\s+"+stamp+r"[^\n]*\n(.+)",chunk,re.S)
        if m:
            text = " ".join(unescape(re.sub(r"<[^>]*>", "",m[3])).split())
            yield seconds(m[1]),seconds(m[2]),re.sub(r"^[A-Z][A-Z .\-]{1,20}: *","",text)


def read(url):
    if not url.startswith("https://ocw.mit.edu/courses/"):
        raise ValueError("Expected an MIT OpenCourseWare URL")
    with urlopen(url,timeout=25) as resp:
        return resp.read(2500000).decode("utf8",errors="replace")


def publisher(row):
    video, page = row["video"], row["page"]
    html = read(page)
    if not re.fullmatch(r"[a-zA-Z0-9_-]{11}",video) or "/embed/"+video not in html:
        raise ValueError(f"Publisher video ID changed: {video}")
    source = unescape(re.search(r'data-downloadlink\s*=\s*"([^"]+)"',html)[1])
    source = urljoin(page, source).replace("http://","https://").replace("https://www.archive.org/","https://archive.org/")
    if urlparse(source).scheme != "https" or urlparse(source).hostname not in {"archive.org","ocw.mit.edu"}:
        raise ValueError("Unrecognized publisher download link")
    return page,html,source


def load(row, folder):
    video = row["video"]
    page,html,source = publisher(row)
    vtt = urljoin(page,unescape(re.search(r'<track[^>]*?src="([^"]+\.vtt)"',html)[1]))
    t, length = float(row["start"]),float(row["seconds"])
    if t < 0 or not 16 <= length <= 27:
        raise ValueError("Invalid clip bounds")
    ref = [(a,b,text) for a,b,text in cues(read(vtt)) if a >= t-.001 and b <= t+length+.001]
    if len(ref) < 4:
        raise ValueError(f"Check caption timings: {video}")
    path = folder/"samples"/f"{video}.pcm"
    if not path.exists():
        data = subprocess.check_output([
            "ffmpeg","-nostdin","-v","error","-threads","1","-rw_timeout","15000000",
            "-ss",str(t),"-i",source,"-t",str(length),"-map","0:a:0",
            "-ar","16000","-ac","1","-f","s16le","pipe:1"],timeout=100)
        if abs(len(data)/32000-length) >= .18:
            raise ValueError(f"Incomplete sample: {video}")
        path.write_bytes(data)
    digest = sha256(path.read_bytes()).hexdigest()
    if digest != row["pcm_sha256"]:
        print(f"{video}: decoded PCM differs, check publisher file and FFmpeg version")
    return dict(id=video,course=row["course"],page=page,t=t,duration=length,cues=ref,hash=digest)


def visual(row,folder):
    # Match the four seconds at offset six to the corresponding PCM.
    dest = folder/"video"
    dest.mkdir(exist_ok=True)
    target = dest/(row["video"]+".mp4")
    if target.exists():
        return
    _,_,url = publisher(row)
    tmp = target.with_suffix(".partial.mp4")
    subprocess.run([
        "ffmpeg","-nostdin","-hide_banner","-loglevel","error","-y","-threads","1",
        "-rw_timeout","20000000","-ss",str(round(float(row["start"])+5,3)),"-i",url,
        "-an","-sn","-map_metadata","-1","-vf",
        "fps=10,trim=start=1,setpts=PTS-STARTPTS,scale=848:480:force_original_aspect_ratio=decrease,pad=848:480:(ow-iw)/2:(oh-ih)/2",
        "-frames:v","40","-threads","1","-vcodec","libx264","-crf","17","-pix_fmt","yuv420p",
        str(tmp)],check=True,timeout=100)
    count = subprocess.check_output(["ffprobe","-v","error","-select_streams","v:0",
        "-show_entries","stream=nb_frames","-of","csv=p=0",str(tmp)])
    if int(count) != 40:
        raise ValueError("Expected 40 frames")
    tmp.replace(target)


def companions():
    # A fixed permutation of the original 100 files. Never use the paired
    # signal for the ASR timing update. No self-pair or same-course pair.
    root = Path(__file__).resolve().parents[2]
    with (root/"docs"/"youtube-100.csv").open(encoding="utf-8-sig") as file:
        rows = list(csv.DictReader(file))
    other = rows[14:] + rows[:14]
    for i,row in enumerate(rows):
        if row["course"] == other[i]["course"]:
            j = next(j for j,b in enumerate(other)
                     if row["course"] != b["course"] and rows[j]["course"] != other[i]["course"])
            other[i],other[j] = other[j],other[i]
    return {a["video"]:b for a,b in zip(rows,other)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("folder",type=Path)
    parser.add_argument("--count",type=int,default=100)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    (args.folder/"samples").mkdir(exist_ok=True,parents=True)
    manifest = args.folder/"manifest.json"
    journal = args.folder/"rounds.jsonl"
    entries = json.loads(manifest.read_text()) if manifest.exists() else []
    with (root/"docs"/"youtube-100.csv").open(encoding="utf-8-sig") as source:
        rows = list(csv.DictReader(source))
    if not 1 <= args.count <= len(rows):
        raise ValueError("Select a count from 1 to the number of published samples")
    done = len(journal.read_text().splitlines()) if journal.exists() else 0
    if done > args.count or done > len(entries):
        raise ValueError("Cannot truncate an existing study. Use a larger count or a fresh folder.")
    paired = companions()
    for i, row in enumerate(rows[:args.count]):
        if i >= done:
            visual(row,args.folder)
            partner = paired[row["video"]]
            if not (args.folder/"samples"/(partner["video"]+".pcm")).exists():
                load(partner,args.folder)
        if i < len(entries):
            entry = entries[i]
            if (entry["id"],entry["page"],entry["t"],entry["duration"]) != (
                    row["video"],row["page"],float(row["start"]),float(row["seconds"])):
                raise ValueError("Existing manifest uses a different sample. Use a fresh folder.")
            path = args.folder/"samples"/(entry["id"]+".pcm")
            if i < done or (path.exists() and sha256(path.read_bytes()).hexdigest() == entry["hash"]):
                continue
            raise ValueError(f"Missing or modified PCM for {entry['id']}. Use a fresh folder.")
        entries.append(load(row,args.folder))
        temp = manifest.with_suffix(".tmp")
        temp.write_text(json.dumps(entries))
        temp.replace(manifest)
        print(len(entries),row["video"],flush=True)


if __name__ == "__main__":
    main()
