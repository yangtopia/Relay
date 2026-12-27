"""Fetch selected speech files from the publisher's ZIPs, never redistribute."""
import csv
from concurrent.futures import ThreadPoolExecutor, as_completed
from functools import lru_cache
import hashlib
from io import BytesIO
from pathlib import Path
import struct
import subprocess
import wave
import zipfile
import zlib
from sample import BUILD, MANIFEST, PIN, REF, LENGTH, STEP, window

HOST = "https://mm.kaist.ac.kr/datasets/voxconverse/data/voxconverse_{}_wav.zip"


def request(url,span):
    return subprocess.check_output(["curl","-fsSL","--retry","3","--max-time","155",
                                    "--range",span,url])


@lru_cache(maxsize=2)
def directory(subset):
    # Range-addressed ZIP with ordinary (non-ZIP64) offsets.
    tail = request(HOST.format(subset),"-65536")
    index = zipfile.ZipFile(BytesIO(tail))
    base = index.getinfo(index.namelist()[0]).header_offset
    return {Path(i.filename).stem:(i.header_offset-base,i) for i in index.infolist()
            if i.filename.lower().endswith(".wav") and not i.filename.startswith("__MACOSX/")}


def read_audio(subset,name):
    loc,info = directory(subset)[name]
    n = info.compress_size
    raw = request(HOST.format(subset),f"{loc}-{loc+n+512}")
    if raw[:4]!=b'PK\x03\x04':
        raise ValueError(f"ZIP header error {name}")
    body = 30+sum(struct.unpack_from("<HH",raw,26))
    blob = raw[body:body+n]
    if info.compress_type==zipfile.ZIP_DEFLATED:
        blob = zlib.decompress(blob,-15)
    if len(blob)!=info.file_size or zlib.crc32(blob)!=info.CRC:
        raise ValueError(f"ZIP member check failed for {name}")
    with wave.open(BytesIO(blob)) as f:
        if (f.getframerate(),f.getnchannels(),f.getsampwidth()) != (16000,1,2):
            raise ValueError("expected mono PCM16 at 16 kHz")
        return f.readframes(f.getnframes())


def prepare(row):
    subset,name = row["subset"],row["clip"]
    path = BUILD / "pcm" / (name+".pcm")
    selection = window(subset,name)
    if not selection or any(str(row[k]) != str(v) for k,v in selection.items()):
        raise ValueError("annotation or sample mismatch for "+name)
    if not path.exists():
        audio = read_audio(subset,name)
        parts = []
        for key,size in [("start_cs",LENGTH),("clean_a_cs",STEP),("clean_b_cs",STEP)]:
            i = int(row[key])*320
            parts.append(audio[i:i+size*320])
        payload = b"".join(parts)
    else:
        payload = path.read_bytes()
    digest = hashlib.sha256(payload).hexdigest()
    if len(payload)!=320*(LENGTH+2*STEP) or row.get("sha256",digest)!=digest:
        raise ValueError("PCM mismatch for "+name)
    if not path.exists():
        path.write_bytes(payload)
    return name,digest


def main():
    if not REF.exists():
        subprocess.run(["git","clone","--quiet","https://github.com/joonson/voxconverse.git",str(REF)],check=True)
        subprocess.run(["git","-C",str(REF),"checkout","--quiet",PIN],check=True)
    if subprocess.check_output(["git","-C",str(REF),"rev-parse","HEAD"],text=True).strip()!=PIN:
        raise ValueError("expected VoxConverse v0.3 pinned labels")
    (BUILD/"pcm").mkdir(parents=True,exist_ok=True)
    with MANIFEST.open() as f:
        rows=list(csv.DictReader(f))
    for subset in ["dev","test"]:
        if any(r['subset']==subset and not (BUILD/'pcm'/(r['clip']+'.pcm')).exists() for r in rows):
            print("index",subset,len(directory(subset)),flush=True)
    with ThreadPoolExecutor(3) as pool:
        jobs=[pool.submit(prepare,r) for r in rows]
        for i,fut in enumerate(as_completed(jobs)):
            print(i+1,*fut.result(),flush=True)


if __name__=="__main__":
    main()
