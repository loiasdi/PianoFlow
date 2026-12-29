"""Offline regression suite; run from engine with python3 -m unittest test_engine."""

import unittest, tempfile, math
from pathlib import Path
import mido, numpy as np
from song import read, slot, X, LEAD, onset_groups
from motion import Motion
from score import Score
from anatomy import animate, pads, space_fingers

ROOT = Path(__file__).resolve().parent.parent / "示例"


def fixture(path, notes, bpm=120):
    mid = mido.MidiFile(type=0, ticks_per_beat=480)
    tr = mido.MidiTrack()
    mid.tracks.append(tr)
    tr.append(mido.MetaMessage("set_tempo", tempo=mido.bpm2tempo(bpm)))
    events = []
    for n, at, dur, c in notes:
        for t, v in ((at, 80), (at + dur, 0)):
            events.append((t, mido.Message("note_on", channel=c, note=n, velocity=v)))
    prev = 0
    for tick, msg in sorted(events, key=lambda e: e[0]):
        msg.time = tick - prev
        prev = tick
        tr.append(msg)
    mid.save(path)


class StudioTests(unittest.TestCase):
    def check_timeline(self, song):
        motion = Motion(song)
        score = Score(song)
        for i in range(len(song.pages)):
            a = score.page(i)
            self.assertGreater(int(a.max()), 150)
        for e in song.events:
            self.assertTrue(all(0 < v < 1 for v in e["xy"]), e)
            self.assertGreater(e["off"], e["at"])
            self.assertGreaterEqual(e["sound"], e["at"])
            a = motion.frame(e["at"], 1280, 720, e["page"])
            if "finger" not in e:
                self.assertEqual(a[slot(e["pitch"]), 2], 0)
                self.assertEqual(a[2, 1], 1)
            else:
                self.assertEqual(a[slot(e["pitch"]), 2], 1)
                h = 120 + 32 * e["hand"]
                f = e["finger"]
                self.assertAlmostEqual(a[h + 5 + 4 * f, 0], X(e["pitch"]), places=4)
                self.assertEqual(a[h + 22 + f, 1], 1)
        for t in np.linspace(0, song.duration, 12, endpoint=False):
            p = max(0, np.searchsorted(song.pages, t, side="right") - 1)
            a = motion.frame(t, 1280, 720, p)
            self.assertTrue(np.isfinite(animate(a, t)).all())

    def test_automatic_split_covers_both_tenths(self):
        from scipy.spatial import cKDTree

        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "split.mid"
            notes = [42, 50, 57, 58, 73]
            fixture(p, [(n, 0, 190, 0) for n in notes])
            for synced in (True, False):
                s = read(p, synced=synced)
                self.assertEqual([e["hand"] for e in s.events], [0, 0, 0, 1, 1])
                m = Motion(s)
                self.assertFalse(s.summary["warnings"])
                t = s.events[0]["at"]
                a = m.frame(t, 1280, 720, 0)
                v = animate(a, t).reshape(2, -1, 8)[:, :, :3]
                self.assertGreater(cKDTree(v[0]).query(v[1])[0].min(), 0.10)
                for e in s.events:
                    n, h, f = e["pitch"], e["hand"], e["finger"]
                    self.assertEqual(a[slot(n), 2], 1)
                    self.assertAlmostEqual(a[125 + h * 32 + f * 4, 0], X(n), places=4)
            locked = read(p, split=60)
            Motion(locked)
            self.assertEqual([e["hand"] for e in locked.events], [0, 0, 0, 0, 1])
            self.assertEqual(
                [e["pitch"] for e in locked.events if "finger" not in e], [58]
            )

    def test_repeat_frames_reserve_a_visible_return_when_possible(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "repeats.mid"
            for fps in (30, 60):
                for ticks in (48, 60, 72, 96):
                    for phase in range(8):
                        offset = phase * 960 // (8 * fps)
                        fixture(p, [(88, offset + ticks * i, 40, 0) for i in range(16)])
                        s = read(p, synced=True)
                        timing = [
                            (e["tick"], e["stop"], e["at"], e["sound"])
                            for e in s.events
                        ]
                        m = Motion(s, fps=fps)
                        self.assertEqual(
                            timing,
                            [(e["tick"], e["stop"], e["at"], e["sound"]) for e in s.events],
                        )
                        # Integer ceil: which frame can first show each onset?
                        hits = [(e["tick"] * fps + 959) // 960 for e in s.events]
                        frames = [
                            m.frame(i / fps, 1280, 720, 0)
                            for i in range(hits[-1] + 1)
                        ]
                        crowded = any(j <= i + 1 for i, j in zip(hits, hits[1:]))
                        self.assertEqual(bool(s.summary["warnings"]), crowded)
                        key = slot(88)
                        for i, j in zip(hits, hits[1:]):
                            case = (fps, ticks, phase, i, j)
                            self.assertGreaterEqual(frames[i][key, 2], 0.85, case)
                            # Adjacent strike frames leave no space for an up frame.
                            if j <= i + 1:
                                continue
                            low = min(frames[i + 1 : j], key=lambda a: a[key, 2])
                            self.assertLessEqual(low[key, 2], 0.25, case)
                            f = s.events[0]["finger"]
                            self.assertLess(low[152 + 22 + f, 1], 0.3, case)

    def test_repeat_pad_lifts_on_actual_output_frames(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "lift.mid"
            for n in (73, 76):
                for fps in (30, 60):
                    fixture(p, [(n, 16 + i * 60, 40, 0) for i in range(4)])
                    s = read(p, synced=True)
                    m = Motion(s, fps=fps)
                    f = s.events[0]["finger"]
                    heights = []
                    for frame in range(math.ceil(16 * fps / 960), math.ceil(76 * fps / 960)):
                        t = frame / fps
                        a = m.frame(t, 1280, 720, 0)
                        v = animate(a, t).reshape(2, -1, 8)
                        heights.append(v[1, pads[f], 2].min())
                    self.assertGreater(max(heights) - heights[0], 0.25)

    def test_repeat_moves_the_entire_simultaneous_chord_to_new_grip(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "repeat_with_chord.mid"
            # The repeated 49 sorts AFTER 41. It must start a group with 41,
            # not split the two simultaneous strikes across consecutive grips.
            fixture(
                p,
                [(49, 0, 14, 0), (41, 15, 33, 0), (49, 15, 32, 0), (38, 16, 40, 0)],
            )
            s = read(p, split=60, synced=True)
            self.assertEqual(
                [[e["pitch"] for e in g] for g in s.groups], [[49], [41, 49, 38]]
            )
            m = Motion(s)
            for e in s.events:
                self.assertGreater(e["release"], 0)
                self.assertGreater(e["off"], e["at"])
                a = m.frame(e["at"], 1280, 720, e["page"])
                self.assertEqual(a[slot(e["pitch"]), 2], 1)

    def test_chord_window_respects_repeats_and_short_releases(self):
        def note(pitch, at, off=0.1):
            return dict(pitch=pitch, at=at, off=off)

        def sizes(events, window=0.046):
            return [len(g) for g in onset_groups(events, window)]

        chord = [note(60, 0), note(64, 0.024), note(67, 0.046)]
        self.assertEqual(sizes(chord), [3])
        self.assertEqual(sizes(chord, 0.024), [2, 1])
        self.assertEqual(sizes([note(60, 0), note(60, 0.020)]), [1, 1])
        self.assertEqual(sizes([note(60, 0, 0.026), note(64, 0.030)]), [1, 1])

    def test_staggered_tenth_keeps_timing_and_all_fingers(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "tenth.mid"
            notes = [(48, 0), (52, 6), (64, 10), (76, 12), (88, 14)]
            fixture(p, [(n, t, 50, 0) for n, t in notes])
            s = read(p, synced=True)
            self.assertEqual(len(s.groups), 1)
            self.assertEqual([e["hand"] for e in s.events], [0, 0, 0, 1, 1])
            self.check_timeline(s)
            self.assertEqual(len({(e["hand"], e["finger"]) for e in s.events}), 5)
            for e, (n, t) in zip(s.events, notes):
                self.assertEqual((e["pitch"], e["tick"], e["stop"]), (n, t, t + 50))
                self.assertAlmostEqual(e["at"], t / 960)
                self.assertAlmostEqual(e["sound"], (t + 50) / 960)

    def test_inner_voice_does_not_force_a_treble_jump(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "register.mid"
            notes = [(n, 0, 45, 0) for n in (45, 57, 88, 100)]
            notes += [(n, 100, 45, 0) for n in (48, 52, 64)]
            fixture(p, notes + [(100, 200, 45, 0)])
            s = read(p, synced=True)
            self.assertEqual([e["hand"] for e in s.events], [0, 0, 1, 1, 0, 0, 0, 1])
            self.check_timeline(s)

    def test_extra_voice_marked_only_when_showing_hands(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "wide.mid"
            fixture(
                p, [(72, 0, 45, 0), (96, 0, 45, 0), (48, 28, 45, 0), (52, 28, 45, 0)]
            )
            for visible in (True, False):
                s = read(p, split=80, synced=True)
                m = Motion(s, show_hands=visible)
                self.assertEqual(
                    [e["pitch"] for e in s.events if "finger" not in e], [72]
                )
                self.assertEqual(len(s.events), 4)
                self.assertEqual(bool(s.summary["warnings"]), visible)
                a = m.frame(0.032, 1280, 720, 0)
                self.assertEqual(a[2, 1], int(visible))
                self.assertEqual(a[slot(72), 2], int(not visible))
                self.assertEqual(a[201, 3] < 0, visible)
                self.assertEqual(a[slot(96), 2], 1)
                for n in (48, 52):
                    self.assertEqual(a[slot(n), 2], 1)

    def test_return_after_jump_is_not_a_stationary_repeat(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "return.mid"
            notes = [(n, t, 44, 0) for t in (0, 180) for n in (72, 84)]
            fixture(p, notes + [(96, 90, 44, 0)])
            s = read(p, split=60, synced=True)
            m = Motion(s)
            first, last = [e for e in s.events if e["pitch"] == 72]
            self.assertEqual(first["finger"], last["finger"])
            self.assertNotIn("repeat", first)
            a = m.frame(90 / 960, 1280, 720, 0)
            self.assertEqual(a[slot(96), 2], 1)
            self.assertEqual(a[slot(72), 2], 0)
            self.assertGreater(a[157 + 4 * first["finger"], 0] - X(72), 4)

    def test_short_repeats_at_preview_frame_rate(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "short.mid"
            fixture(p, [(88, 60 * i, 40, 0) for i in range(16)])
            s = read(p, split=60, synced=True)
            m = Motion(s)
            for e in s.events:
                t = math.ceil(e["at"] * 30) / 30
                self.assertGreater(m.frame(t, 1280, 720, 0)[slot(88), 2], 0.85)

    def test_hover_spacing_never_displaces_anchored_fingers(self):
        goal = np.zeros((5, 3))
        goal[:, 0] = [-2, 0.4, 0.1, 0.2, 2]
        before = goal.copy()
        space_fingers(goal, np.array([1, 0, 1, 0, 1]))
        np.testing.assert_array_equal(goal[::2], before[::2])
        np.testing.assert_array_equal(goal[:, 1:], before[:, 1:])
        self.assertGreater(np.diff(goal[:, 0]).min(), 0.64)

    def test_roll_hold_does_not_crowd_out_live_notes(self):
        from scene import parameters

        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "roll.mid"
            notes = [(36, 0, 60000, 0), (81, 56000, 240, 1)]
            notes.extend((72, i * 48, 24, 1) for i in range(1050))
            fixture(path, notes)
            song = read(path, split=60)
            motion = Motion(song, show_hands=False)
            t = song.events[-1]["at"] - 0.5
            for ratio in (0, 1):
                par = parameters(motion, t, 720, 1280, 0, 30, ratio, 0, True, False, False)
                self.assertEqual(par[4, 1], 2)
                np.testing.assert_array_equal(par[1024:1026, 0], [X(36), X(81)])
                self.assertTrue(np.all(par[1024:1026, 2] > 0))

    def test_score_short_notes_preserve_rests(self):
        from score import xml
        from xml.etree import ElementTree

        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "rest.mid"
            fixture(path, [(72, 0, 120, 0), (72, 240, 120, 0)])
            song = read(path, split=60)
            data, _ = xml(song.bars, song.ppq, True)
            notes = ElementTree.fromstring(data).findall(".//note")
            self.assertEqual([n.findtext("duration") for n in notes[:3]], ["4", "4", "4"])
            self.assertIsNotNone(notes[1].find("rest"))
            self.check_timeline(song)

    def test_tempo_pedal(self):
        s = read(ROOT / "星汐.mid")
        self.assertEqual((len(s.pages), len(s.events)), (4, 83))
        self.assertAlmostEqual(
            s.pages[3], LEAD + 12 * 60 / 110 + 6 * 60 / 119, places=4
        )
        self.assertTrue(any(e["sound"] > e["off"] + 0.4 for e in s.events))
        self.check_timeline(s)

    def test_single_track_odd_page_meter_change(self):
        s = read(ROOT / "琉璃花园.mid")
        self.assertEqual(s.bars[-1]["meter"], (6, 8))
        self.assertEqual(len(s.bars), 5)
        self.assertEqual(set(e["hand"] for e in s.events), {0, 1})
        self.check_timeline(s)

    def test_track_and_split(self):
        self.check_timeline(read(ROOT / "余晖.mid"))
        s = read(ROOT / "余晖.mid", track=1, split=60)
        self.assertTrue(
            all(
                e["track"] == 1 and e["hand"] == int(e["pitch"] >= 60) for e in s.events
            )
        )
        self.check_timeline(s)

    def test_range_empty_pages_repeats_and_overlap(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "test 中文.midi"
            fixture(
                p,
                [
                    (21, 0, 480, 0),
                    (108, 0, 240, 0),
                    (40, 0, 180, 9),
                    (60, 7680, 240, 0),
                    (60, 7890, 300, 0),
                    (60, 7890, 100, 1),
                    (60, 8190, 120, 0),
                ],
            )
            s = read(p)
            self.assertEqual(len(s.events), 5)
            self.assertEqual(len(s.pages), 3)
            self.check_timeline(s)

    def test_solo_and_dense(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "solo.mid"
            fixture(p, [(60 + j % 12, j * 120, 100, 0) for j in range(66)])
            s = read(p)
            self.assertEqual({e["hand"] for e in s.events}, {1})
            self.check_timeline(s)
            fixture(p, [(n, 0, 120, 0) for n in [60, 62, 64, 65, 67, 69, 71]])
            s = read(p, split=60)
            self.check_timeline(s)
            self.assertTrue(s.summary["warnings"])

    def test_repeated_accompaniment_stays_left(self):
        cases = [
            ([[62, 66, 69, 81, 93], [62, 69, 74], [69, 81]], 74),
            ([[60, 63, 70, 86], [60, 63], [67, 75, 84]], 75),
            ([[21, 108], [21, 108]], 108),
        ]
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "chords.mid"
            for chords, cut in cases:
                fixture(
                    p,
                    [
                        (n, i * 215, 160, 0)
                        for i, chord in enumerate(chords)
                        for n in chord
                    ],
                )
                song = read(p)
                self.assertTrue(
                    all(e["hand"] == int(e["pitch"] >= cut) for e in song.events)
                )
                m = Motion(song)
                for t in np.arange(LEAD, LEAD + 0.5, 1 / 60):
                    frame = m.frame(t, 1080, 1920, 0)
                    self.assertLess(
                        frame[125:142:4, 0].max(), frame[157:174:4, 0].min()
                    )

    def test_reassign_overrides_legacy_channels(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "legacy.mid"
            chords = [[62, 66, 69, 81, 93], [62, 69, 74], [69, 81]]
            fixture(
                p,
                [
                    (n, i * 215, 160, int(i == 1 or n >= 74))
                    for i, chord in enumerate(chords)
                    for n in chord
                ],
            )
            original = read(p)
            revised = read(p, split=-1)
            self.assertTrue(all(e["hand"] == e["channel"] for e in original.events))
            self.assertTrue(
                all(e["hand"] == int(e["pitch"] >= 74) for e in revised.events)
            )
            for a, b in zip(original.events, revised.events, strict=True):
                self.assertEqual({**a, "hand": b["hand"]}, b)

    def test_adjacent_hand_handoff(self):
        # The left index plays D#5 while the right hand still holds E5.
        # Preserve the score and check both key contact and deformed geometry.
        from scipy.spatial import cKDTree

        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "handoff.mid"
            phrase = [
                (88, 1),
                (75, 0),
                (76, 0),
                (75, 1),
                (76, 1),
                (75, 0),
                (76, 0),
                (75, 1),
                (76, 1),
                (75, 1),
                (76, 1),
            ]
            fixture(
                path,
                [
                    (n, 200 * i, 400 if i == 4 else 200, h)
                    for i, (n, h) in enumerate(phrase)
                ],
            )
            song = read(path)
            # Pin the source parts: this tiny excerpt lacks the register
            # contrast the MIDI reader uses to infer the two channels.
            for e in song.events:
                e["hand"] = e["channel"]

            def performance():
                return [
                    tuple(
                        e[k]
                        for k in (
                            "pitch",
                            "hand",
                            "tick",
                            "at",
                            "stop",
                            "sound",
                            "velocity",
                        )
                    )
                    for e in song.events
                ]

            original = performance()
            m = Motion(song)
            self.assertEqual(original, performance())
            onset = song.events[5]["at"]
            a = m.frame(onset + 0.05, 1920, 1080, 0)
            for e in song.events[4:6]:
                n, f, h = e["pitch"], e["finger"], 120 + 32 * e["hand"]
                self.assertEqual(a[slot(n), 2], 1)
                self.assertEqual(a[h + 22 + f, 1], 1)
                self.assertAlmostEqual(a[h + 5 + 4 * f, 0], X(n), places=4)
            for t in onset + np.arange(-6, 25) / 60:
                a = m.frame(t, 1920, 1080, 0)
                self.assertGreater(a[152, 0] - a[120, 0], 5.0)
                left, right = animate(a, t).reshape(2, -1, 8)[:, :, :3]
                near = cKDTree(left).query(right, distance_upper_bound=0.12)[0]
                self.assertTrue(np.isinf(near).all(), t)

    def test_same_finger_releases_and_restrikes(self):
        # Match the 208 ms ostinato in Für Elise, plus a fast pair at twice the rate.
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "repeat.mid"
            for n, ticks in [(45, 200), (46, 200), (76, 100), (73, 100)]:
                fixture(path, [(n, i * ticks, ticks, 0) for i in range(6)])
                song = read(path)
                audio = [(e["at"], e["stop"], e["sound"]) for e in song.events]
                m = Motion(song)
                self.assertEqual(
                    audio, [(e["at"], e["stop"], e["sound"]) for e in song.events]
                )
                for e, following in zip(song.events, song.events[1:]):
                    h, f = e["hand"], e["finger"]
                    self.assertEqual(f, following["finger"])
                    bh = 120 + 32 * h
                    t = (e["off"] + following["at"]) / 2
                    up = m.frame(t, 1920, 1080, 0)
                    down = m.frame(following["at"], 1920, 1080, 0)
                    self.assertEqual(up[slot(n), 2], 0)
                    self.assertEqual(down[slot(n), 2], 1)
                    self.assertEqual(up[bh + 22 + f, 1], 0)
                    self.assertEqual(down[bh + 22 + f, 1], 1)
                    # Verify the deformed fingertip pad, not just the controller.
                    hu = animate(up, t).reshape(2, -1, 8)[h, pads[f], 2].min()
                    hd = (
                        animate(down, following["at"])
                        .reshape(2, -1, 8)[h, pads[f], 2]
                        .min()
                    )
                    self.assertGreater(hu - hd, 0.25)
                    self.assertAlmostEqual(up[bh + 5 + 4 * f, 0], X(n), places=4)
                    for fps in (30, 60):
                        frames = range(
                            math.ceil(e["off"] * fps), math.ceil(following["at"] * fps)
                        )
                        self.assertLess(
                            min(
                                m.frame(i / fps, 1920, 1080, 0)[slot(n), 2]
                                for i in frames
                            ),
                            0.4,
                        )

    def test_repeated_chord_preserves_other_hand_hold(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "chord.mid"
            fixture(
                p,
                [(40, 0, 900, 0)]
                + [(n, i * 200, 200, 1) for i in range(4) for n in (65, 69, 72)],
            )
            song = read(p)
            m = Motion(song)
            chord = [e for e in song.events if e["pitch"] == 69]
            for e, nxt in zip(chord, chord[1:]):
                t = (e["off"] + nxt["at"]) / 2
                a = m.frame(t, 1920, 1080, 0)
                self.assertEqual(a[slot(40), 2], 1)
                for n in [65, 69, 72]:
                    self.assertEqual(a[slot(n), 2], 0)
                self.assertTrue(np.isfinite(animate(a, t)).all())

    def test_chord_change_then_two_fast_notes(self):
        # Two complete chord changes, with a return to F4 after one intervening
        # chord. F4 cannot stay down just because it is repeated a moment later.
        from song import black
        from score import xml

        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "cadence.mid"
            changes = [
                (3600, [57, 60], [65, 72], 120),
                (3720, [55, 58, 60], [64, 67, 72], 65),
            ]
            notes = []
            for at, bass, treble, span in changes:
                notes.extend((n, at, 120, 0) for n in bass)
                notes.extend((n, at, span, 1) for n in treble)
            notes.extend(
                [
                    (65, 3785, 26, 1),
                    (69, 3812, 26, 1),
                    (53, 3840, 120, 0),
                    (72, 3840, 480, 1),
                ]
            )
            fixture(path, notes, bpm=72)
            song = read(path)
            self.assertTrue(all(e["hand"] == e["channel"] for e in song.events))
            performance = [
                (e["at"], e["tick"], e["stop"], e["sound"]) for e in song.events
            ]
            m = Motion(song)
            self.assertEqual(
                performance,
                [(e["at"], e["tick"], e["stop"], e["sound"]) for e in song.events],
            )
            page = Score(song)
            page.page(0)
            page.page(1)
            src, _ = xml(song.bars[:2], song.ppq, False)
            self.assertIn("<accidental>flat</accidental>", src)
            self.assertIn("<type>64th</type>", src)
            group = [e for e in song.events if e["tick"] == 3720]
            onset = group[0]["at"]
            fast = [e for e in song.events if 3720 < e["tick"] < 3840]
            self.assertEqual(len(fast), 2)
            self.assertLess(max(e["xy"][0] for e in group), fast[0]["xy"][0])
            self.assertLess(fast[0]["xy"][0], fast[1]["xy"][0])
            for t, expected in [
                (onset, {55, 58, 60, 64, 67, 72}),
                (fast[0]["at"], {55, 58, 60, 65}),
                (fast[1]["at"], {55, 58, 60, 69}),
            ]:
                a = m.frame(t, 1920, 1080, 0)
                self.assertEqual(a[1, 2], 0)
                self.assertEqual(
                    {n for n in range(21, 109) if a[slot(n), 2] > 0.5}, expected
                )
                self.assertEqual(
                    {n for n in range(21, 109) if abs(a[slot(n), 3]) > 0.5}, expected
                )
            a = m.frame(onset, 1920, 1080, 0)
            hands = animate(a, onset).reshape(2, -1, 8)
            for e in group:
                n = e["pitch"]
                vertices = hands[e["hand"], pads[e["finger"]], :3]
                keytop = (
                    0.465 - vertices[:, 1] * 0.17 / 3.91
                    if black(n)
                    else -vertices[:, 1] * 0.34 / 6.15
                )
                error = vertices[:, 2] - keytop
                self.assertLess(abs(error.min()), 0.04, n)
                self.assertLess(abs(vertices[error.argmin(), 0] - X(n)), 0.25, n)

    def test_chord_change_does_not_release_held_note(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "held.mid"
            fixture(
                path,
                [
                    (40, 0, 960, 0),
                    (60, 0, 960, 1),
                    (64, 0, 240, 1),
                    (67, 0, 240, 1),
                    (65, 240, 240, 1),
                    (69, 240, 240, 1),
                ],
            )
            song = read(path)
            m = Motion(song)
            a = m.frame(song.events[-1]["at"], 1920, 1080, 0)
            self.assertEqual(
                {n for n in range(21, 109) if a[slot(n), 2] > 0.5}, {40, 60, 65, 69}
            )

    def test_invalid(self):
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder) / "bad.mid"
            p.write_bytes(b"not a MIDI")
            self.assertRaises(ValueError, read, p)
            fixture(p, [(35, 0, 400, 9)])
            self.assertRaises(ValueError, read, p)


class FingeringTests(unittest.TestCase):
    """Exercise the real MIDI reader and planner, isolating the hand choice."""

    def play(self, groups, hand):
        notes = [
            (n, 200 * i, 200, 0)
            for i, g in enumerate(groups)
            for n in (g if isinstance(g, tuple) else (g,))
        ]
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "exercise.mid"
            fixture(path, notes)
            song = read(path)
            for e in song.events:
                e["hand"] = hand
            Motion(song)
            return "".join(str(e["finger"] + 1) for e in song.events)

    def test_scale_turns(self):
        for seq, left, right in [
            ([60, 62, 64, 65, 67], "54321", "12345"),
            (
                [60, 62, 64, 65, 67, 69, 71, 72, 74, 76, 77, 79, 81, 83, 84],
                "543213214321321",
                "123123412312345",
            ),
            ([65, 67, 69, 70, 72, 74, 76, 77], "54321321", "12341234"),
            ([59, 61, 63, 64, 66, 68, 70, 71], "43214321", "12312345"),
            ([70, 72, 74, 75, 77, 79, 81, 82], "32143213", "21231234"),
            ([57, 59, 60, 62, 64, 65, 67, 69], "54321321", "12312345"),
            (list(range(60, 73)), "1313213131321", "1313123131312"),
        ]:
            for h, expected in enumerate((left, right)):
                with self.subTest(seq=seq, hand=h):
                    self.assertEqual(self.play(seq, h), expected)
                    self.assertEqual(self.play(seq[::-1], h), expected[::-1])

    def test_chord_inversions(self):
        for chord, left, right in [
            ((60, 64, 67), "531", "135"),
            ((60, 63, 67), "531", "135"),
            ((64, 67, 72), "531", "125"),
            ((67, 72, 76), "521", "135"),
        ]:
            for h, expected in enumerate((left, right)):
                with self.subTest(chord=chord, hand=h):
                    self.assertEqual(self.play([chord], h), expected)

    def test_arpeggio_continuation(self):
        notes = [60, 64, 67, 72, 76, 79, 84]
        for h, expected in enumerate(("5321321", "1231235")):
            self.assertEqual(self.play(notes, h), expected)
            self.assertEqual(self.play(notes[::-1], h), expected[::-1])
        self.assertEqual(
            self.play([45, 52, 57, (58, 60), (57, 60), (55, 58, 60), 53], 0)[:3], "521"
        )

    def test_return_from_ornament(self):
        self.assertEqual(
            self.play([76, 75, 76, 75, 76, 71, 74, 72, 69], 1), "545452431"
        )
        self.assertEqual(
            self.play([76, 75, 76, 75, 76, 71, 74, 72, 69, 72, 76, 81, 84, 88], 1)[0:5],
            "54545",
        )

    def test_hold_survives_several_unrelated_attacks(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "held.mid"
            fixture(
                path,
                [(60, 0, 1100, 0)]
                + [(n, 160 + i * 160, 160, 0) for i, n in enumerate([64, 67, 62, 65])],
            )
            song = read(path)
            for e in song.events:
                e["hand"] = 1
            held = song.events[0]
            end = held["off"]
            m = Motion(song)
            self.assertEqual(held["off"], end)
            for e in song.events[1:]:
                self.assertNotEqual(held["finger"], e["finger"])
                self.assertEqual(m.frame(e["at"], 1280, 720, 0)[slot(60), 2], 1)

    def test_chord_leaves_index_free(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "turn.mid"
            fixture(
                path,
                [(p, 0, 108, 0) for p in (64, 67, 72)]
                + [(65, 108, 45, 0), (69, 153, 45, 0), (72, 198, 320, 0)],
            )
            song = read(path)
            for e in song.events:
                e["hand"] = 1
            Motion(song)
            self.assertEqual([e["finger"] + 1 for e in song.events[:4]], [1, 3, 5, 2])


if __name__ == "__main__":
    unittest.main()
