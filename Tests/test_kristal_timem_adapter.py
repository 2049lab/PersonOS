"""Round-trip the external TiMem adapter's speech provenance without a model or a personal library."""

from __future__ import annotations

import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from kristal.domain.memory.external import ExternalChange, ExternalUnit, Ledger
from kristal.infrastructure.memory_frameworks.timem import TiMemModel, TiMemOptions
from timem import Memory


class TiMemSpeech(unittest.TestCase):
    def test_speaker_and_source_survive(self):
        moment = datetime(2025, 1, 1, tzinfo=timezone.utc)
        unit = ExternalUnit(
            ref="line001",
            segment_id="seg01",
            at=moment,
            utc_offset="+00:00",
            speaker="p_3",
            speaker_name="Sam",
            role="participant",
            text="See you tomorrow.",
            content=(),
            rev="rev1",
            end_at=moment + timedelta(seconds=3),
            observation_id="obs01",
            seq=2,
            kind="conversation",
            subtype="transcript.ambient",
            owner_app_id="demo",
            origin="voice-notes",
        )
        actual = []
        original = Memory.add

        def add(mem, *args, **kwargs):
            ref = original(mem, *args, **kwargs)
            actual.append(mem.get(ref))
            return ref

        with tempfile.TemporaryDirectory() as tmp, patch.object(Memory, "add", add):
            adapter = TiMemModel(Path(tmp))
            adapter.configure(TiMemOptions())
            out = adapter.apply("sample", [ExternalChange("add", unit.ref, new=unit)], Ledger("sample"))
            self.assertTrue(out[unit.ref])
        (event,) = actual
        for field in ("observation_id", "kind", "subtype", "origin", "role"):
            self.assertEqual(event.data[field], getattr(unit, field))
        self.assertEqual(event.data["speaker"], "Sam")
        self.assertEqual(event.end, unit.end_at)
        self.assertEqual(event.data["chunks"][0]["role"], "participant")


if __name__ == "__main__":
    unittest.main()
