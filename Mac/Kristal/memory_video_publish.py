"""Join only complete audited video tracks from the same visible byte versions."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import json
import os
from collections import Counter

from story_media import visible

support = Path.home() / "Library/Application Support/PersonOS"
folder = support / "TiMem/production"


def require(v):
    if not v:
        raise ValueError("Incomplete or invalid video")


def join(row):
    def stage(name):
        x = json.loads(
            (folder / "video" / (row["sha"] + "." + name + ".json")).read_bytes()
        )
        require(x["sha"] == row["sha"] and x["id"] == row["id"])
        return x

    video = stage("screen")
    sound = stage("speech")
    scenes = stage("scene")
    frames = video["frames"]
    speech = sound["speech"]
    duration = video["duration"]
    windows = scenes["windows"]
    require(duration == sound["duration"] and video["audio"] == sound["audio"])
    times = [f["time"] for f in frames]
    require(
        times
        and times == sorted(set(times))
        and times[0] >= 0
        and times[-1] <= duration + 0.05
    )
    require(
        all(0 <= s["start"] < s["end"] <= duration + 0.01 and s["text"] for s in speech)
    )
    referred = set()
    end = 0
    for w in windows:
        require(
            w["times"]
            and w["description"]
            and abs(w["start"] - end) < 0.01
            and w["end"] > w["start"]
        )
        end = w["end"]
        require(all(w["start"] - 0.16 <= t <= end + 0.16 for t in w["times"]))
        for i in w["speech"]:
            require(speech[i]["end"] > w["start"] and speech[i]["start"] < end)
            referred.add(i)
    require(referred == set(range(len(speech))) and abs(end - duration) < 0.01)
    return dict(
        video, windows=windows, speech=speech, asr=sound["engine"], vlm=scenes["engine"]
    )


def publish():
    os.umask(0o077)
    tracks = {}
    c = Counter()
    for row in visible(support, Path.home() / "Pictures/PersonOS"):
        if not row["video"]:
            continue
        try:
            x = join(row)
        except (FileNotFoundError, ValueError):
            c["unavailable"] += 1
            continue
        tracks[row["id"]] = x
        c.update(
            seconds=x["duration"],
            frames=len(x["frames"]),
            sampled=x["probed"],
            vlm_frames=sum(len(w["times"]) for w in x["windows"]),
            windows=len(x["windows"]),
            speech=len(x["speech"]),
            asr=int(bool(x["speech"])),
            ocr=int(any(f["text"].strip() for f in x["frames"])),
            silent_track=int(not x["audio"]),
            file_clock=int(x["clock"] == "file_created"),
        )
    print(len(tracks), dict(c))
    if not tracks or c["unavailable"]:
        raise ValueError("Remaining inputs")
    tmp = folder / "video.tmp"
    tmp.write_text(json.dumps(tracks, ensure_ascii=False, separators=(",", ":")))
    tmp.replace(folder / "video.json")


if __name__ == "__main__":
    publish()
