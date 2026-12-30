"""Exercise the shipped Swift helper on generated media. No gallery or archive is opened."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("ffmpeg"), "requires macOS and ffmpeg")
class StoryVisionTest(unittest.TestCase):
    def test_local_text_and_timed_passages(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            helper = folder / "PersonOSVision"
            source = Path(__file__).resolve().parents[1] / "Scripts"
            subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-suppress-warnings",
                            source / "StoryVision.swift", source / "StoryTerms.swift", "-o", helper],
                           check=True, timeout=120)
            (folder / "captions.srt").write_text(
                "1\n00:00:01,000 --> 00:00:02,000\n第一段彩虹\n\n"
                "2\n00:00:05,400 --> 00:00:06,100\nSECOND SIGNAL\n", encoding="utf-8")
            try:
                from PIL import Image, ImageDraw, ImageFont
            except ImportError:
                # Subtitle extraction does not require a font or an OCR fixture.
                frames = ["-f", "lavfi", "-i", "color=blue:s=320x240:d=8:r=24"]
            else:
                font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial.ttf", 97)
                for i, text in enumerate(("CEDAR BEGINNING", "MEADOW SUNSET")):
                    image = Image.new("RGB", (1280, 720), "white")
                    ImageDraw.Draw(image).text((82, 258), text, fill="black", font=font)
                    image.save(folder / f"{i}.png")
                frames = ["-framerate", "1/4", "-i", "%d.png"]
            subprocess.run(["ffmpeg", "-nostdin", "-v", "error", *frames, "-i", "captions.srt",
                            "-map", "0:v", "-map", "1:s", "-r", "24", "-pix_fmt", "yuv420p",
                            "-c:v", "h264_videotoolbox", "-allow_sw", "1", "-c:s", "mov_text", "clip.mp4"],
                           cwd=folder, check=True, timeout=30)
            requests = [dict(id="video", video=True, path=str(folder / "clip.mp4")),
                        dict(id="single", video=True, path=str(folder / "clip.mp4"), seconds=5),
                        dict(id="missing", video=True, path=str(folder / "missing.mp4"))]
            if (folder / "0.png").exists():
                requests.append(dict(id="photo", video=False, path=str(folder / "0.png")))
            process = subprocess.run([helper], input="".join(json.dumps(r) + "\n" for r in requests),
                                     capture_output=True, check=True, text=True, timeout=60)
            results = {r["id"]: r for r in map(json.loads, process.stdout.splitlines())}
            self.assertFalse(results["missing"]["readable"])
            self.assertEqual(results["single"]["passages"], [])
            self.assertAlmostEqual(results["single"]["frame"], 5, delta=0.1)
            passages = results["video"]["passages"]
            self.assertEqual([(p["text"], p["seconds"]) for p in passages if p["kind"] == "subtitle"],
                             [("第一段彩虹", 1), ("SECOND SIGNAL", 5.4)])
            if "photo" in results:
                self.assertIn("CEDAR", results["photo"]["text"])
                self.assertTrue(any(p["kind"] == "ocr" and p["seconds"] >= 4 and "MEADOW" in p["text"]
                                    for p in passages))


if __name__ == "__main__":
    unittest.main()
