"""Exercise the actual staged Python files without importing any desktop modules."""
import json
import math
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
STAGE = ROOT / "build/ios/Tests"
subprocess.run(["bash", ROOT / "mobile/Tools/stage.sh", STAGE], check=True)
sys.path.insert(0, str(STAGE / "app"))
# Mido and packaging are pure Python. Never import iOS NumPy on the Mac.
for package in ("mido", "packaging"):
    shutil.copytree(ROOT / "build/ios/iphoneos" / package, STAGE / "app" / package,
                    dirs_exist_ok=True)
import numpy as np
import mido
from pf_mobile import Project, plan, preflight, sample
from song import slot


def fixture(path, attacks):
    midi = mido.MidiFile(type=0, ticks_per_beat=480)
    tr = midi.add_track()
    last = 0
    for tick, key, velocity in sorted(
        (t + delta, n, velocity) for t, n in attacks
        for delta, velocity in ((0, 80), (40, 0))
    ):
        tr.append(mido.Message("note_on", note=key, velocity=velocity, time=tick - last))
        last = tick
    midi.save(path)


class Mobile(unittest.TestCase):
    def test_examples_and_mesh(self):
        for name, count in (("星汐", 83), ("余晖", 65), ("琉璃花园", 46)):
            path = STAGE / "Demos" / (name + ".mid")
            data = json.loads(plan(path, 0, 30, 0.0, -1))
            self.assertEqual(sum(bool(n["finger"]) for n in data["notes"]), count)
            a, v = sample(12, 720, 1280, 0)
            self.assertEqual((a.nbytes, v.nbytes), (32768, 1280576))
            self.assertTrue(a[4, 1] > 0)
            self.assertEqual(a[3, 3], 0)
            self.assertTrue(np.isfinite(v).all())
            sample(data["frames"] - 1, 1280, 720, 5)
            b, u = sample(12, 720, 1280, 0)
            np.testing.assert_array_equal(a, b)
            np.testing.assert_array_equal(v, u)
        for name in ("scipy", "verovio", "PIL", "onnxruntime"):
            self.assertNotIn(name, sys.modules)

    def test_grand_staff_and_sync(self):
        for name in ("星汐", "余晖", "琉璃花园"):
            project = Project(STAGE / "Demos" / (name + ".mid"), 0, 30)
            song = project.motion.song
            systems = project.summary["systems"]
            self.assertEqual([s["at"][0] for s in systems], song.pages)
            for page in systems:
                codes = {m[0] for m in page["marks"]}
                self.assertTrue({0xE050, 0xE062} <= codes)
            for event in song.events:
                x, y = event["xy"]
                self.assertTrue(0 < x < 1 and 0 < y < 1)
                if (event["page"] + 1) * 2 <= len(song.bars):
                    self.assertEqual(int(x * 2), event["bar"] % 2)
            for k in [0, 15, project.frames - 1]:
                p, a = project.sample(k, 1280, 720, 0, True)
                q, b = project.sample(k, 1280, 720, 0, False)
                self.assertEqual((p[3, 3], q[3, 3]), (1, 0))
                np.testing.assert_array_equal(p[8:1024], q[8:1024])
                np.testing.assert_array_equal(a, b)

    def test_score_columns_keep_chords_and_restrikes(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "columns.mid"
            for attacks in ([(0, 72), (20, 72)], [(1900, 72), (1919, 72)]):
                fixture(path, attacks + [(1920, 48)])  # fit two bars on one line
                project = Project(path, 60, 60)
                a, b = project.motion.song.events[:2]
                width = project.summary["systems"][0]["width"]
                self.assertGreater((b["xy"][0] - a["xy"][0]) * width, 1.5)
                self.assertAlmostEqual(b["at"] - a["at"], (attacks[1][0] - attacks[0][0]) / 960)
            fixture(path, [(59, 48), (61, 72)])
            project = Project(path, 60, 30)
            a, b = project.motion.song.events
            self.assertEqual(a["xy"][0], b["xy"][0])
            self.assertAlmostEqual(b["at"] - a["at"], 2 / 960)

    def test_score_stems_fit_page(self):
        for name in ("星汐", "余晖", "琉璃花园"):
            project = Project(STAGE / "Demos" / (name + ".mid"), 0, 30)
            self.assertTrue(project.summary["systems"])
            for page in project.summary["systems"]:
                for mark in page["marks"]:
                    self.assertGreaterEqual(mark[2], 0)
                    self.assertLessEqual(mark[2] + (mark[4] if len(mark) == 5 else 0),
                                         page["height"] + 1e-9)

    def test_meter_and_tempo_at_measure_starts(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "meters.mid"
            midi = mido.MidiFile(type=0, ticks_per_beat=480)
            track = midi.add_track()
            track.append(mido.MetaMessage("set_tempo", tempo=666667, time=1920))
            track.append(mido.MetaMessage("time_signature", numerator=3, denominator=4))
            track.append(mido.Message("note_on", note=60, time=1440))
            track.append(mido.Message("note_off", note=60, time=120))
            midi.save(path)
            project = Project(path, 60, 30, start=2.34)
            first, second = project.summary["systems"]
            self.assertEqual(first["meter"] + second["meter"], ["4/4", "3/4", "3/4"])
            self.assertEqual(first["bpm"] + second["bpm"], [120, 90, 90])
            self.assertAlmostEqual(second["at"][0], 2.34 + 3 * 0.666667)
            self.assertEqual(second["turnFrame"], 61)

    def test_page_and_note_turn_on_same_clip_frame(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "turn.mid"
            midi = mido.MidiFile(type=0, ticks_per_beat=480)
            track = midi.add_track()
            track.append(mido.MetaMessage("set_tempo", tempo=mido.bpm2tempo(65)))
            track.append(mido.Message("note_on", note=72, time=3840))
            track.append(mido.Message("note_off", note=72, time=240))
            midi.save(path)
            start = 7.724616 - 19 / 30
            for fps in (30, 60):
                project = Project(path, 60, fps, start)
                turn = 19 * fps // 30
                self.assertEqual(project.summary["systems"][1]["turnFrame"], turn)
                self.assertEqual(project.summary["posterFrame"], turn)
                before = project.sample(turn - 1, 720, 1280, 0, True)[0]
                after = project.sample(turn, 720, 1280, 0, True)[0]
                self.assertEqual((before[201, 2], after[201, 2]), (1, 0))
                self.assertGreater(after[slot(72), 2], 0.99)

    def test_score_empty_bars_and_chords(self):
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "bars.mid"
            fixture(source, [(0, 21), (0, 108), (5760, 58), (5760, 60), (5760, 61)])
            project = Project(source, 60, 30)
            self.assertEqual(len(project.summary["systems"]), 2)
            self.assertIn(0xE4E3, [m[0] for m in project.summary["systems"][0]["marks"]])
            for e in project.motion.song.events:
                self.assertTrue(all(0 < pos < 1 for pos in e["xy"]))

    def test_split_override_and_reset(self):
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "五音.mid"
            fixture(source, [(0, key) for key in (42, 50, 57, 58, 73)])
            for split in (0, 60, -1):
                summary = json.loads(plan(source, split, 30, 0.0, -1))
                notes = summary["notes"]
                self.assertEqual([n["pitch"] for n in notes if n["finger"] is None],
                                 [58] if split == 60 else [])
                if split != 60:
                    self.assertEqual([n["hand"] for n in notes], [0, 0, 0, 1, 1])

    def test_clip_grid(self):
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "连击.mid"
            for ticks in (60, 72, 96):
                fixture(source, [(i * ticks, 88) for i in range(16)])
                for fps in (30, 60):
                    for phase in range(8):
                        start = 0.34 - phase / (fps * 8)
                        pr = Project(source, 0, fps, start)
                        hits = [math.ceil((e["at"] - start) * fps - 1e-8) for e in pr.summary["notes"]]
                        values = [pr.motion.frame(start + i / fps, 720, 1280, 0)[slot(88), 2]
                                  for i in range(hits[-1]+1)]
                        self.assertGreaterEqual(min(values[k] for k in hits), 0.85)
                        for i, j in zip(hits, hits[1:]):
                            if j > i + 1:
                                self.assertLessEqual(min(values[i+1:j]), 0.25)

    def test_clip_progress_and_exact_grid(self):
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "短.mid"
            fixture(source, [(0, 60)])
            for fps in (30, 60):
                first = Project(source, 0, fps)
                start = first.summary["notes"][0]["at"] - 1 / fps
                clip = Project(source, 0, fps, start)
                self.assertEqual(clip.summary["posterFrame"], 1)
                self.assertGreater(clip.sample(1, 720, 1280, 0)[0][slot(60), 2], 0.99)
                end = first.summary["duration"]
                tail = Project(source, 0, fps, end - 0.1)
                self.assertEqual(tail.frames, fps // 10)
                self.assertEqual(tail.sample(0, 720, 1280, 0)[0][4, 3], 0)
                self.assertEqual(tail.sample(tail.frames-1, 720, 1280, 0)[0][4, 3], 1)
                self.assertEqual(Project(source, 0, fps, end - 1e-12).frames, 1)

    def test_trim_duration(self):
        path = STAGE / "Demos" / "星汐.mid"
        for fps in (30, 60):
            clip = json.loads(plan(path, 0, fps, 1.7, -1, 5.0))
            self.assertEqual(clip["frames"], fps * 5)
            self.assertLess(clip["posterFrame"], clip["frames"])
            self.assertEqual(sample(clip["frames"] - 1, 720, 1280, 0)[0][4, 3], 1)
            tail = json.loads(plan(path, 0, fps, clip["duration"] - 0.5, -1, 5.0))
            self.assertEqual(tail["frames"], fps // 2)
        full = Project(path, 0, 30)
        self.assertGreater(full.frames, 360)
        self.assertEqual(full.frames, math.ceil(full.summary["duration"] * 30 - 1e-8))
        self.assertEqual(Project(path, 0, 30, length=12.1).frames, 363)
        for bad in (0, -1, float("nan"), float("inf"), 1801):
            with self.assertRaises(ValueError):
                plan(path, 0, 30, 0, -1, bad)

    def test_full_minutes(self):
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "long.mid"
            fixture(source, [(0, 60), (288000, 72)])
            for fps in (30, 60):
                p = Project(source, 0, fps)
                self.assertGreater(p.frames, fps * 300)
                self.assertEqual(p.sample(p.frames - 1, 720, 1280, 0)[0][4, 3], 1)
                self.assertEqual(Project(source, 0, fps, 10, -1, 180).frames, fps * 180)

    def test_video_clock_survives_library_copy(self):
        from transcribe import write_transcription
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "take.mid"
            count = 1040400
            write_transcription(source, count / 16000, [[0.25, 1, 60, 88, 1]],
                                [], lambda *_: None, pcm_samples=count)
            copied = Path(d) / "copy.mid"
            shutil.copyfile(source, copied)
            project = Project(copied, 0, 30)
            self.assertAlmostEqual(project.summary["notes"][0]["at"], 0.25, places=3)
            self.assertEqual(project.summary["duration"], count / 16000)
            self.assertEqual(project.frames, 1951)

    def test_import_limits_precede_voice_planning(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "limits.mid"
            with patch("voices.separate", side_effect=AssertionError("planned rejected MIDI")):
                fixture(path, [(i * 12, 38 if i % 2 else 75) for i in range(20001)])
                with self.assertRaisesRegex(ValueError, "20000"):
                    Project(path, 0, 30)
                midi = mido.MidiFile(type=0, ticks_per_beat=480)
                track = midi.add_track()
                track.append(mido.MetaMessage("set_tempo", tempo=300000))
                track.append(mido.Message("note_on", note=72, time=1920 * 1000))
                track.append(mido.Message("note_off", note=72, time=40))
                midi.save(path)
                with self.assertRaisesRegex(ValueError, "1000 小节"):
                    Project(path, 0, 30)

    def test_empty_recognition_has_mobile_guidance(self):
        from pf_mobile.recognize import recognize
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "empty.f32"
            source.write_bytes(bytes(1600 * 4))
            dest = source.with_suffix(".mid")
            with self.assertRaisesRegex(ValueError, "第一条音轨"):
                recognize(source, dest, 1, lambda *_: bytes(1001 * (4 * 88 + 3) * 4))
            self.assertFalse(dest.exists())

    def test_native_window_splice(self):
        from io import BytesIO
        from pf_mobile.recognize import windows
        def run(samples, _):
            self.assertEqual(samples.size, 160000)
            clock = np.arange(1001, dtype="<f4") + 500 * len(starts)
            starts.append(samples[0])
            return b"".join(np.repeat(clock, n).tobytes() for n in [88] * 4 + [1] * 3)

        starts = []
        source = BytesIO(np.ones(200000, dtype="<f4").tobytes())
        chunks = list(windows(source, 0.75, 1647, run))
        self.assertEqual(starts, [0, 0.75, 0.75])
        for i in range(7):
            merged = np.concatenate([chunk[i] for chunk in chunks])
            np.testing.assert_array_equal(merged[:, 0], np.arange(1647))

    def test_rebound_warnings_only_in_clip(self):
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "尾段连击.mid"
            fixture(source, [(0, 60), (12480, 60), (12500, 60)])
            self.assertFalse(Project(source, 0, 30, length=12).summary["warnings"])
            self.assertIn("同键连击", Project(source, 0, 30, 13).summary["warnings"][0])

    def test_midi_boundaries_and_track_names(self):
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "测试.mid"
            header = b"MThd\0\0\0\6\0\0\0\1\1\xe0MTrk"
            for body in (b"\0\0", b"\0\0\0\1\x80", b"\0\0\0\1\0", b"\0\0\0\2\0\xff",
                         b"\0\0\0\3\0\x90\x3c", b"\0\0\0\4\x81\x81\x81\x81"):
                source.write_bytes(header + body + (b"" if len(body) < 4 else b"MTrk"))
                with self.assertRaises(ValueError):
                    preflight(source)
            midi = mido.MidiFile(type=1)
            for key in (40, 75):
                tr = midi.add_track("a" * 4096)
                tr.append(mido.Message("note_on", note=key))
                tr.append(mido.Message("note_off", note=key, time=480))
            midi.save(source)
            for track in (0, 1):
                data = json.loads(plan(source, 0, 30, 0, track))
                self.assertEqual(len(data["tracks"]), 2)
                self.assertEqual(len(data["tracks"][track]["name"]), 128)
                self.assertEqual(data["notes"][0]["pitch"], (40, 75)[track])

    def test_vendor_chunks_do_not_change_performance(self):
        original = STAGE / "Demos/余晖.mid"
        data = original.read_bytes()
        first = 8 + int.from_bytes(data[4:8], "big")
        second = first + 8 + int.from_bytes(data[first+4:first+8], "big")
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "extensions.mid"
            extended = (data[:first] + b"XFIH" + (4).to_bytes(4, "big") + b"MTrk"
                        + data[first:second] + b"XFKM" + bytes(4) + data[second:])
            source.write_bytes(extended)
            for track in (-1, 0, 1):
                self.assertEqual(plan(source, 0, 30, 0, track), plan(original, 0, 30, 0, track))
            self.assertEqual(source.read_bytes(), extended)
            for broken in (b"XFIH" + bytes(4), b"XFKM" + bytes([255])*4 + data[second:]):
                source.write_bytes(data[:second] + broken)
                with self.assertRaises(ValueError):
                    plan(source, 0, 30, 0, -1)

    def test_invalid_input_and_frame(self):
        path = STAGE / "Demos/星汐.mid"
        plan(path, 0, 30, 0.0, -1)
        for args in ((0, 25, 0), (0, 30, 100), (120, 30, 0)):
            with self.assertRaises(ValueError):
                plan(path, *args, -1)
        with self.assertRaises(ValueError):
            sample(-1, 720, 1280, 0)
        with tempfile.TemporaryDirectory() as d:
            invalid = Path(d) / "truncated.mid"
            invalid.write_bytes(path.read_bytes()[:-1])
            with self.assertRaises(ValueError):
                plan(invalid, 0, 30, 0.0, -1)
        self.assertEqual(sample(0, 720, 1280, 0)[0].shape, (2048, 4))


if __name__ == "__main__":
    unittest.main()
