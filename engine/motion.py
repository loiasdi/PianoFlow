"""Plan a path through feasible chord grips, then sample camera, key and hand poses."""

from bisect import bisect_right
from itertools import combinations
from math import ceil, sin, pi, exp, cos
import numpy as np
from song import MAX_SPAN, X, slot, black
from fingering import chord_cost, conflicts, select

HOME = np.array([-2.46, -0.94, 0.05, 1.06, 2.06])
IDLE = [5.15, 4.23, 4.07, 4.4, 4.43]


def smooth(x):
    x = min(1.0, max(0.0, x))
    return x * x * (3 - 2 * x)


def keyY(n, f):
    return (
        [3.57, 3.25, 3.17, 3.24, 3.54] if black(n) else [5.20, 4.72, 4.64, 4.59, 4.76]
    )[f]


def choices(g, sign):
    for fingers in combinations(range(5), len(g)):
        if (
            len(g) > 1
            and abs(g[-1]["pitch"] - g[0]["pitch"]) >= 9
            and (fingers[0] != 0 or fingers[-1] != 4)
        ):
            continue
        offsets = [X(e["pitch"]) - sign * HOME[f] for e, f in zip(g, fingers)]
        center = (min(offsets) + max(offsets)) / 2
        cost = sum((v - center) ** 2 for v in offsets) * 2.5 + chord_cost(g, fingers)
        for e, f in zip(g, fingers):
            cost += [0.28, 0.03, 0, 0.1, 0.32][f] + black(e["pitch"]) * [
                2,
                0.1,
                0,
                0,
                1.2,
            ][f]
        yield center, dict(zip(fingers, g)), cost


def handoffs(events):
    """Mark opposing notes close enough to compete for a playing position."""
    recent = [{}, {}]
    crowded = set()
    for e in events:
        h, n, now = e["hand"], e["pitch"], e["at"]
        for other in range(n - 2, n + 3):
            q = recent[1 - h].get(other)
            if not q or now - q["off"] > 0.23 or abs(X(n) - X(other)) > 1.08:
                continue
            crowded.update((e["id"], q["id"]))
            # Leave the outgoing finger time to clear the incoming hand.
            # Preserve genuinely overlapping notes, raw ticks, and pedal audio.
            dt = now - q["at"]
            if q["off"] <= now + 0.012 and dt > 0.05:
                q["off"] = min(q["off"], now - min(0.098, 0.46 * dt))
        recent[h][n] = e
    return crowded


def grips(g, sign, crowded):
    for center, bind, cost in choices(g, sign):
        for f, e in bind.items():
            if e["id"] not in crowded:
                continue
            # Approach shared keys from the inside of each hand, using a
            # thumb for white keys or the index finger for raised keys.
            costs = (4, 0, 10, 24, 38) if black(e["pitch"]) else (0, 8, 18, 32, 48)
            cost += costs[f]
            if len(bind) == 1 and f <= 1:
                center += sign * (0.48 if f == 0 else 1.21)
        yield center, bind, cost


def plan(song, h, crowded, show_hands):
    sign = 2 * h - 1
    groups = []
    for onset in song.groups:
        notes = [e for e in onset if e["hand"] == h]
        if notes:
            groups.append(notes)
    if not groups:
        return [], [], []
    layers = []
    dropped = 0
    for g in groups:
        g.sort(key=lambda e: e["pitch"] * sign)
        # Only the grip is reduced. Staff, MIDI and audio keep every note.
        if len(g) > 5 or abs(X(g[0]["pitch"]) - X(g[-1]["pitch"])) > MAX_SPAN:
            spans = [
                g[i:j]
                for i in range(len(g))
                for j in range(i + 1, min(i + 5, len(g)) + 1)
                if abs(X(g[i]["pitch"]) - X(g[j - 1]["pitch"])) <= MAX_SPAN
            ]
            best = max(
                spans,
                key=lambda a: (
                    len(a),
                    sum(e["velocity"] for e in a),
                    a[-1]["pitch"] * sign,
                ),
            )
            dropped += len(g) - len(best)
            g[:] = best
        layers.append(list(grips(g, sign, crowded)))
    times = [min(e["at"] for e in g) for g in groups]
    if dropped and show_hands:
        song.summary["warnings"].append(
            "左右"[h] + f"手超出可用指法，{dropped} 个音用青色光点标记"
        )
    path = select(groups, times, layers, sign, crowded, HOME)
    active = {}
    poses = []
    byfinger = [[] for f in range(5)]
    for i, j in enumerate(path):
        center, bind, _ = layers[i][j]
        now = times[i]
        for f, e in list(active.items()):
            if conflicts(f, e, center, bind, sign, HOME):
                gap = min(
                    0.205,
                    0.067 + 0.035 * abs(center - poses[-1][0]),
                    (now - e["at"]) * 0.75,
                )
                # Reserve a visible recovery stroke on the same key. Only the
                # mechanical release moves; stop ticks and pedal sound stay intact.
                interval = now - e["at"]
                same_key = f in bind and bind[f]["pitch"] == e["pitch"]
                if same_key:
                    gap = max(gap, min(0.108, interval * 0.50))
                # Keep short attacks visible at 30 fps. On large leaps the
                # hand needs the full travel time more than a longer hold.
                if same_key or abs(center - poses[-1][0]) < 5.0:
                    gap = min(gap, max(interval * 0.45, interval - 1 / 30))
                e["off"] = min(e["off"], now - gap)
            if e["off"] <= now:
                del active[f]
        for f, e in bind.items():
            e["finger"] = f
            e["grip"] = i
            byfinger[f].append(e)
            active[f] = e
        fingers = sorted(active)
        xs = {f: sign * (X(e["pitch"]) - center) for f, e in active.items()}
        base = HOME + np.interp(range(5), fingers, [xs[f] - HOME[f] for f in fingers])
        dark = any(black(e["pitch"]) for e in active.values())
        ys = np.array(IDLE) - 0.55 * dark
        for f, e in active.items():
            ys[f] = keyY(e["pitch"], f)
        poses.append(
            np.r_[
                center,
                6.19 - 0.38 * dark - 0.24 * (0 in active and black(active[0]["pitch"])),
                base * sign + center,
                ys,
            ]
        )
    return times, poses, [([e["at"] for e in notes], notes) for notes in byfinger]


def articulation(events, hands):
    """Release a completed voice before the following stroke on that hand.

    A note-off marks the end, not the beginning, of key return at a
    connected boundary. Never shorten an independent held voice or use
    pedal-extended sound as a physical contact time.
    """
    for e in events:
        if "grip" not in e:
            continue
        ts = hands[e["hand"]][0]
        end = e["off"]
        k = bisect_right(ts, end - 0.006, lo=e["grip"] + 1)
        if k == len(ts) or ts[k] - end > 0.105:
            continue
        # The same-key rebound already reserves its own clear interval.
        if e.get("repeat") == ts[k]:
            continue
        beat = ts[k]
        window = min(0.060, (beat - e["at"]) * 0.42)
        e["off"] = min(end, beat - window)
        e["release"] = min(e["release"], beat - e["off"], window * 0.76)


def frame_index(seconds, fps):
    """First sampled frame at or after an offset, allowing grid roundoff."""
    return ceil(seconds * fps - 1e-8)


def time_rebounds(events, fps, show_hands, origin=0.0, clip_frames=None):
    """Fit mechanical key return between sampled strikes, never move onsets.

    Reserve the first frame at/after each strike. When a return can be
    displayed, target the spare frame nearest the natural rebound apex.
    A sub-two-frame trill may have no spare frame at all.
    """
    crowded_taps = 0
    last = {}
    for e in events:
        old = last.get(e["pitch"])
        last[e["pitch"]] = e
        if old is None or e["at"] - old["off"] >= 0.20:
            continue
        hit = frame_index(old["at"] - origin, fps)
        following = frame_index(e["at"] - origin, fps)
        if (
            old.get("repeat") == e["at"]
            and old["grip"] + 1 == e["grip"]
            and hit < following
            and old["off"] < (origin + hit / fps)
            and e["at"] - old["at"] < 0.10
        ):
            # Hold a stationary tap until its first frame. Re-bound the
            # two ramps to avoid overlap even for sub-frame intervals.
            old["off"] = (origin + hit / fps)
            ramp = (e["at"] - old["off"]) * 0.39
            old["release"] = min(old["release"], ramp)
            e["attack"] = min(e["attack"], ramp)
        if following <= hit + 1:
            visible = clip_frames is None or 0 <= hit <= following < clip_frames
            if visible and (not show_hands or ("finger" in old and "finger" in e)):
                crowded_taps += 1
            continue
        apex = round((old["off"] + e["at"] - 2 * origin) * fps * 0.5)
        up = origin + min(following - 1, max(hit + 1, apex)) / fps
        # Leave room for smooth release on both sides of the up frame.
        lead = min(old["release"], (up - (origin + hit / fps)) * 0.60)
        old["off"] = min(old["off"], up - lead)
        old["release"] = min(old["release"], up - old["off"])
        e["attack"] = min(e["attack"], e["at"] - up)
    return crowded_taps


def press(e, t):
    return smooth(1 + (t - e["at"]) / e["attack"]) * smooth(
        1 - (t - e["off"]) / e["release"]
    )


def flash(e, t):
    return (
        smooth(1 + (t - e["at"]) / min(0.014, e["attack"]))
        * smooth(1 - (t - e["off"]) / e["release"])
        * (0.8 + e["velocity"] / 335 + 0.23 * exp(-abs(t - e["at"]) * 17))
    )


class Motion:
    def __init__(self, song, show_hands=True, fps=30, origin=0.0, clip_frames=None):
        self.show_hands = show_hands
        self.song = song
        self.crowded = crowded = handoffs(song.events)
        self.hands = [plan(song, h, crowded, show_hands) for h in range(2)]
        last = {}
        self.keys = np.zeros((2048, 4), np.float32)
        for n in range(21, 109):
            self.keys[slot(n)] = [1, X(n), 0, 0]
        self.times = []
        self.ends = []
        end = -1
        for e in song.events:
            self.times.append(e["at"])
            end = max(end, e["off"] + 0.25, e["at"] + 0.64)
            self.ends.append(end)
            e["attack"] = 0.032
            e["release"] = 0.104
            for tag in [("key", e["pitch"])] + (
                [("finger", e["hand"], e["finger"])] if "finger" in e else []
            ):
                if tag in last:
                    prev = last[tag]
                    gap = e["at"] - prev["off"]
                    same = e["pitch"] == prev["pitch"]
                    if gap <= 0:
                        raise ValueError("指法时序冲突")
                    # Non-overlapping envelopes let the key return before it is struck
                    # again, including repetitions passed to a different finger.
                    dur = gap * (0.39 if same else 0.45)
                    e["attack"] = min(e["attack"], dur)
                    prev["release"] = min(prev["release"], dur)
                    if (
                        same
                        and tag[0] == "finger"
                        and gap < 0.20
                        and prev.get("next_key") == e["at"]
                    ):
                        # A repeated pitch does not imply a stationary finger:
                        # the same hand may travel away during the interval.
                        poses = self.hands[e["hand"]][1]
                        home = X(e["pitch"]) - (2 * e["hand"] - 1) * HOME[e["finger"]]
                        if all(
                            abs(pose[0] - home) <= 2.4
                            for pose in poses[prev["grip"] + 1 : e["grip"]]
                        ):
                            prev["repeat"] = e["at"]
                    if tag[0] == "key":
                        prev["next_key"] = e["at"]
                last[tag] = e
        # Settle key releases before the next lateral attack, including unused fingers.
        for h, (ts, poses, fingers) in enumerate(self.hands):
            for ft, notes in fingers:
                for e in notes:
                    k = e["grip"] + 1
                    if k < len(ts) and e["off"] < ts[k]:
                        dx = abs(poses[k][0] - poses[k - 1][0])
                        gap = ts[k] - e["off"]
                        if dx > 1.25:
                            e["release"] = min(e["release"], max(0.028, gap * 0.45))
                    i = e["grip"]
                    if i and abs(poses[i][0] - poses[i - 1][0]) > 3.5:
                        e["attack"] = min(
                            e["attack"], max(0.027, (ts[i] - ts[i - 1]) * 0.29)
                        )
        articulation(song.events, self.hands)
        crowded_taps = time_rebounds(song.events, fps, show_hands, origin, clip_frames)
        if crowded_taps:
            tip = "，建议使用高清 60 fps" if fps == 30 else ""
            song.summary["warnings"].append(
                f"{fps} fps 下有 {crowded_taps} 处同键连击没有独立回弹帧{tip}"
            )
        # A dense final beat needs the entire current system until the barline.
        # Do not superimpose the new page on a chord or run in progress.
        self.hold_page = set()
        for page, boundary in enumerate(song.pages[1:]):
            last = bisect_right(self.times, boundary - 1e-6)
            start = bisect_right(self.times, boundary - 0.34)
            if last - start >= 3:
                self.hold_page.add(page)
        self.cam = []
        for i in range(int(song.duration) + 2):
            window = song.events[
                bisect_right(self.ends, i - 0.68) : bisect_right(self.times, i + 1.13)
            ]
            if not window and self.cam:
                self.cam.append(self.cam[-1])
                continue
            xx = [X(e["pitch"]) for e in (window or song.events[:1])]
            lo, hi = min(xx), max(xx)
            self.cam.append(
                np.array([(lo + hi) / 2, max(27.5, (hi - lo + 6.1) * 1.075)])
            )

        # Equivalent to gaussian_filter1d(sigma=.48, mode="nearest", radius=2).
        kernel = np.exp(-0.5 * (np.arange(-2, 3) / 0.48) ** 2)
        kernel /= kernel.sum()
        self.cam = np.stack([
            np.convolve(np.pad(axis, 2, mode="edge"), kernel, "valid")
            for axis in np.asarray(self.cam).T
        ], axis=1)

    def hand(self, B, h, t):
        ts, poses, fingers = self.hands[h]
        sign = 2 * h - 1
        if not ts:
            B[0] = [100 * sign, 6.19, 2, sign]
            for f in range(5):
                B[5 + 4 * f] = [sign * (100 + HOME[f]), IDLE[f], 1.2, 0.34]
            return
        i = max(0, bisect_right(ts, t) - 1)
        j = min(i + 1, len(ts) - 1)
        d = ts[j] - ts[i]
        span = min(0.32, d * 0.82)
        w = smooth((t - ts[j] + span) / max(0.001, span))
        pose = poses[i] * (1 - w) + poses[j] * w
        cx, cy = pose[:2]
        # Keep the metacarpals near anchored fingers until they release. The wrist
        # may lead slightly, but a sustained low note must not stretch the hand.
        anchors = []
        for f, (ft, notes) in enumerate(fingers):
            ix = bisect_right(ft, t)
            for e in notes[max(0, ix - 1) : ix + 1]:
                w0 = smooth(1.0 - max(0, e["at"] - t, t - e["off"]) / 0.079)
                if w0 > 0:
                    anchors.append((X(e["pitch"]) - sign * HOME[f], w0))
        if anchors:
            lo = min(cx + (x - cx) * weight for x, weight in anchors)
            hi = max(cx + (x - cx) * weight for x, weight in anchors)
            mid = 0.5 * (lo + hi)
            limit = max(0.0, 0.86 - 0.5 * (hi - lo))
            cx = mid + max(-limit, min(limit, cx - mid))
        move = sin(w * pi) * min(1, abs(poses[i][0] - poses[j][0]) / 2)
        lift = 0.5 * smooth(
            (t - max(q[-1]["off"] for _, q in fingers if q)) / 0.68
        ) + 0.40 * smooth((ts[0] - t) / 0.34)
        cz = (
            1.84
            + 0.12 * cos(2 * pi * (t - ts[0]) / max(0.3, self.song.beat) + 2.3)
            + 0.37 * move
            + 0.9 * lift
            + 0.075 * sin(t * 4.1 + h)
        )
        rebound = 0.0
        B[0] = [cx, cy, cz, sign]
        B[1] = [cx - sign * 0.17, cy + 2.38, cz - 0.22, 0.0]
        for f, (ft, notes) in enumerate(fingers):
            ix = bisect_right(ft, t)
            near = notes[max(0, ix - 1) : ix + 1]
            x, y = pose[2 + f], pose[7 + f]
            key = max(
                near,
                key=lambda e: (press(e, t), -max(0, e["at"] - t, t - e["off"])),
                default=None,
            )
            p = press(key, t) if key else 0.0
            contact = p
            repeating = ix and notes[ix - 1]["off"] < t < notes[ix - 1].get(
                "repeat", -1
            )
            if key:
                n = key["pitch"]
                q = 1 - smooth(max(0, key["at"] - t, t - key["off"]) / 0.14)
                if (
                    ix
                    and ix < len(notes)
                    and notes[ix - 1]["off"] < t
                    and notes[ix]["at"] - notes[ix - 1]["off"] < 0.24
                ):
                    old, new = notes[ix - 1], notes[ix]
                    u = smooth((t - old["off"]) / (new["at"] - old["off"]))
                    x = (1 - u) * X(old["pitch"]) + u * X(new["pitch"])
                    y = (1 - u) * keyY(old["pitch"], f) + u * keyY(new["pitch"], f)
                else:
                    x = (1 - q) * x + q * X(n)
                    y = (1 - q) * y + q * keyY(n, f)
            z = (
                1.02
                + 0.37 * smooth((4.18 - y) / 0.58)
                + 0.14 * (f in (1, 2))
                + lift
                + 0.49 * move
                + 0.09 * sin(t * 6 + f * 1.5)
            )
            r = [0.403, 0.343, 0.348, 0.328, 0.288][f]
            # Take up the distance to the key before its downward travel.
            # Clamp preparation to the available free interval for that finger.
            prepare = key and not repeating and key["id"] not in self.crowded
            if prepare and key["at"] > t:
                free = key["at"] - notes[ix - 1]["off"] if ix else 1.0
                approach = min(0.082, free * 0.49)
                if approach > key["attack"]:
                    contact = max(
                        contact,
                        smooth(
                            1
                            - (key["at"] - t - key["attack"])
                            / (approach - key["attack"])
                        ),
                    )
            elif prepare and p > 0:
                contact = smooth(p / 0.62)
                contact = max(contact, p)
            if key and not repeating:
                # A fast jump can put the *next* key several octaves away
                # during preparation. Do not pin a hovering finger to it.
                home = cx + sign * HOME[f]
                distance = abs(X(n) - home)
                if distance > 2.35:
                    follow = max(p, smooth((3.25 - distance) / 0.90))
                    contact = min(contact, follow)
                    x = home + (x - home) * follow
            if repeating:
                # Track the same lateral target, not the key surface. The pad
                # clears the key between strokes; the wrist follows a little.
                old, new = notes[ix - 1], notes[ix]
                gap = new["at"] - old["off"]
                # Follow the same sampled release envelope as the key. A
                # separate fixed-phase arc can leave the pad down on an up frame.
                arc = 1.0 - p
                lift_height = (0.49 + 0.24 * new["velocity"] / 127) * smooth(gap / 0.055)
                if f == 0:
                    lift_height *= 0.79
                rebound = max(rebound, arc * lift_height)
                x, y = X(n), keyY(n, f) - 0.12 * arc * lift_height
                bk = black(n)
                contact = 1.0 - arc
                B[27 + f] = [slot(n), bk, 1.0, p]
                z = (0.465 if bk else 0) + r + arc * lift_height
                z -= (0.17 / 3.91 if bk else 0.34 / 6.15) * y * p
            elif contact > 0:
                if prepare:
                    x += contact * (X(n) - x)
                    y += contact * (keyY(n, f) - y)
                bk = black(n)
                B[27 + f] = [slot(n), bk, contact, p]
                z = (
                    z * (1 - contact)
                    + ((0.465 if bk else 0) + r) * contact
                    - (0.17 / 3.91 if bk else 0.34 / 6.15) * y * p
                )
            B[5 + 4 * f] = [x, y, z, r]
            B[22 + f] = [
                max((flash(e, t) for e in near), default=0),
                contact,
                t - ft[ix - 1] if ix else 5,
                ft[ix] - t if ix < len(ft) else 5,
            ]

        if rebound:
            # A held chord inhibits the small follow-through of the palm.
            bounce = 0.19 * rebound * (1 - 0.8 * float(B[22:27, 1].max()))
            B[0:2, 2] += bounce

    def frame(self, t, W, H, page):
        i = int(t)
        u = smooth(t - i)
        center, width = self.cam[i] * (1 - u) + self.cam[i + 1] * u
        a = self.keys.copy()
        a[0] = [W, H, W / width, center]
        a[2, 0] = self.times[-1]
        pages = self.song.pages
        wipe = 0
        if page + 1 < len(pages) and page not in self.hold_page:
            dur = min(0.62, (pages[page + 1] - pages[page]) * 0.4)
            wipe = smooth(1 + (t - pages[page + 1]) / dur)
        a[1] = [t, 0, wipe, 0]
        i = 0
        for e in self.song.events[
            bisect_right(self.ends, t) : bisect_right(self.times, t + 0.32)
        ]:
            n = e["pitch"]
            dt = t - e["at"]
            if dt >= 0.64 and t >= e["off"] + 0.25:
                continue
            f = flash(e, t)
            p = press(e, t)
            idx = slot(n)
            sign = 2 * e["hand"] - 1
            extra = self.show_hands and "finger" not in e
            if extra:
                # Never clear the state of a nearby played strike on this key.
                a[2, 1] = 1
            else:
                a[idx, 2] = max(a[idx, 2], p)
                if f > abs(a[idx, 3]):
                    a[idx, 3] = f * sign
            if 201 + 2 * i >= 1024:
                raise ValueError("同一时刻击键过密，请选择单独钢琴轨。")
            rel = e["page"] - page
            x, y = e.get("xy", (0.5, 0.5))
            a[200 + 2 * i] = [0.041 + 0.918 * x, 0.053 + 0.332 * y, X(n), dt]
            a[201 + 2 * i] = [
                f, sign, rel if rel in (0, 1) else -1, -1 if extra else black(n)
            ]
            i += 1
        a[1, 1] = i
        for h in (0, 1):
            self.hand(a[120 + 32 * h :][:32], h, t)
        # Share the available space. Prefer moving a resting hand, with a
        # small, bounded adjustment to the wrist when both are playing.
        left, right = a[120:152], a[152:184]
        gap = right[0, 0] - left[0, 0]
        if gap < 6.55:
            slack = []
            for block in (left, right):
                distance = min(float(block[22:27, 2:].min()), 1.0)
                slack.append(
                    (1.0 - float(block[22:27, 1].max())) * smooth(distance / 0.10)
                )
            # A fingertip with a key target stays pinned, including during
            # the lift between repeated notes. Only loose fingers follow.
            need = max(0.0, 6.22 - gap)
            total = sum(slack)
            wrist = min(0.48, 0.5 * need * max(0.0, 1.0 - total))
            for i, block in enumerate((left, right)):
                free = need * slack[i] / max(1.0, total)
                shift = (2 * i - 1) * (free + wrist)
                block[1, 3] = smooth((6.55 - gap) / 0.75)
                block[:2, 0] += shift
                block[5:22:4, 0] += shift * (1.0 - block[27:32, 2])
        return a
