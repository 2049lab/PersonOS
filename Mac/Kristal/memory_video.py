"""Offline, resumable acquisition. The caller supplies a local Anything2Knowledge install."""

import collections
import json
import os
import subprocess
import sys
import tempfile
import wave
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

os.umask(0o077)
sys.path.insert(0, str(Path(__file__).resolve().parent))
from anything2knowledge import adaptive, media
from story_media import visible

support = Path.home() / "Library/Application Support/PersonOS"
folder = support / "TiMem/production/video"
runtime = support / "Runtime/timem-video"


def assets():
    return [
        x for x in visible(support, Path.home() / "Pictures/PersonOS") if x["video"]
    ]


def thumbnails(path):
    # A2K thumbnail format, with macOS hardware decoding for camera video.
    from PIL import Image

    size = adaptive.SIZE[0] * adaptive.SIZE[1] * 3
    args = [
        "ffmpeg",
        "-nostdin",
        "-v",
        "error",
        "-hwaccel",
        "videotoolbox",
        "-i",
        str(path),
        "-map",
        "0:v:0",
        "-an",
        "-filter_threads",
        "1",
        "-vf",
        "fps=4:start_time=0:round=up:eof_action=pass,scale=256:144:flags=fast_bilinear",
        "-pix_fmt",
        "rgb24",
        "-threads",
        "1",
        "-f",
        "rawvideo",
        "-",
    ]
    with subprocess.Popen(
        args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
    ) as proc:
        while buf := proc.stdout.read(size):
            yield Image.frombytes("RGB", adaptive.SIZE, buf)
        if proc.wait():
            raise ValueError("Video decode failed")


def sample(path, seconds):
    # For camera motion, retain the largest transition per motion run plus
    # every abrupt cut. For slides use A2K's original change proposals.
    diffs = []

    def listen():
        prev = None
        for im in thumbnails(path):
            diffs.append(0 if prev is None else adaptive.difference(prev, im))
            prev = im
            yield im

    times, n = adaptive.proposals(listen(), 4)
    by_time = collections.defaultdict(list)
    motion = sum(d > 8 for d in diffs) > len(diffs) * 0.55
    for t in times:
        if t < seconds:
            by_time[int(t / (4 if motion else 2))].append(t)
    keep = {0.0}
    for group in by_time.values():

        def score(t):
            return diffs[round(t * 4)]

        keep.add(max(group, key=score))
        keep.update(
            t
            for t in group
            if score(t) >= max(80, 2.8 * diffs[max(0, round(t * 4) - 1)])
        )
    if seconds > 1:
        keep.add(round(seconds - 0.25, 5))
    return sorted(keep), n, len(times)


def pictures(row, path, duration, audio):
    times, n, k = sample(path, duration)

    def capture(times):
        payload = "".join(
            json.dumps(dict(id=str(i), path=str(path), video=True, seconds=t)) + "\n"
            for i, t in enumerate(times)
        )
        run = subprocess.run(
            [runtime / "Vision"],
            input=payload.encode(),
            capture_output=True,
            check=True,
        )
        value = [json.loads(x) for x in run.stdout.splitlines()]
        if len(value) != len(times):
            raise ValueError("Partial vision pass")
        return value

    frames = {}
    for r in capture(times):
        t = r["frame"]
        if r["readable"] and t is not None and 0 <= t <= duration + 0.05:
            frames[t] = dict(time=t, text=r["text"], labels=r["labels"])
    if not frames:
        raise ValueError("Missing frames")
    return dict(
        engine="a2k-adaptive-4-hw/Vision",
        probed=n,
        candidates=k,
        requested=len(times),
        frames=sorted(frames.values(), key=lambda r: r["time"]),
    )


def transcribe(row, path, duration, audio):
    import numpy as np
    import sherpa_onnx as so

    speech = []
    if audio:
        cfg = so.VadModelConfig()
        cfg.silero_vad.model = str(runtime / "silero_vad.onnx")
        cfg.silero_vad.threshold = 0.55
        cfg.silero_vad.min_silence_duration = 0.45
        cfg.silero_vad.max_speech_duration = 22
        cfg.silero_vad.min_speech_duration = 0.35
        cfg.sample_rate = 16000
        vad = so.VoiceActivityDetector(cfg, buffer_size_in_seconds=60)
        window = cfg.silero_vad.window_size

        def drain():
            while not vad.empty():
                start = vad.front.start / 16000
                clip = vad.front.samples
                end = min(duration, start + len(clip) / 16000)
                stream = recognizer.create_stream()
                stream.accept_waveform(16000, clip)
                recognizer.decode_stream(stream)
                text = stream.result.text.strip()
                if text and end > start:
                    speech.append(
                        dict(start=round(start, 4), end=round(end, 4), text=text)
                    )
                vad.pop()

        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            wav = Path(tmp) / "audio.wav"
            media.audio_chunk(path, 0, duration, wav)
            with wave.open(str(wav)) as r:
                while block := r.readframes(window):
                    data = (
                        np.frombuffer(block, dtype=np.int16).astype(np.float32) / 32768
                    )
                    vad.accept_waveform(data)
                    drain()
            vad.flush()
            drain()
    return dict(engine="a2k-audio/Silero/SenseVoice", speech=speech)


def process(row):
    target = folder / (row["sha"] + "." + mode + ".json")
    if target.is_file() and (mode != "screen" or "-hw/" in target.read_text()):
        return "cached"
    try:
        path = Path(row["path"])
        if media.fingerprint(path) != row["sha"]:
            raise ValueError("Stale asset")
        duration, audio = media.video_info(path)
        result = fn(row, path, duration, audio)
        tmp = target.with_suffix(".tmp")
        tmp.write_text(
            json.dumps(
                dict(
                    id=row["id"],
                    sha=row["sha"],
                    at=row["at"],
                    clock=row["clock"],
                    duration=duration,
                    audio=audio,
                    **result,
                ),
                ensure_ascii=False,
            )
        )
        tmp.replace(target)
        return "ok"
    except Exception as exc:
        if os.environ.get("DIAG"):
            raise
        return type(exc).__name__


if __name__ == "__main__":
    mode = sys.argv[1]
    fn = {"speech": transcribe, "screen": pictures}[mode]
    if mode == "speech":
        import sherpa_onnx as so

        models = next(p for p in runtime.glob("sherpa-onnx-sense-*") if p.is_dir())
        recognizer = so.OfflineRecognizer.from_sense_voice(
            model=str(next(models.glob("*.onnx"))),
            tokens=str(models / "tokens.txt"),
            use_itn=True,
            num_threads=3,
        )
    rows = assets()
    print("visible", len(rows))
    counts = collections.Counter()
    with ThreadPoolExecutor(max_workers=2 if mode == "screen" else 1) as pool:
        for n, res in enumerate(pool.map(process, rows), 1):
            counts[res] += 1
            if n % 15 == 0 or n == len(rows):
                print(n, dict(counts))
