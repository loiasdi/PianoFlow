"""Two-bar systems in staff spaces. Only display positions are quantized."""
from score import grid, rhythm, spelling

# SMuFL Bravura: rest/flag levels and accidental symbols.
LEVEL = {1: 4, 2: 3, 3: 3, 4: 2, 6: 2, 8: 1, 12: 1}
DOTS = {3, 6, 12, 24, 48}


def staff_y(n, letter, hand):
    # Treble B4 and bass D3 are the respective middle lines.
    return ((41 if hand else 29) - (n // 12 * 7 + "CDEFGAB".index(letter))) / 2


def prepare(bar, ppq, aliases):
    """Lay out rhythms and stems before fitting the two staves."""
    columns = grid(bar, ppq)
    num, den = bar["meter"]
    beat = 24 if den == 8 and num % 3 == 0 else 16
    voices = {1: [], 0: []}
    for hand, runs in voices.items():
        seen = {}
        last_beat = None
        for t, d, group in rhythm(bar, ppq, columns, hand, aliases):
            notes = []
            for n, event in sorted(group.items()):
                letter, alter, changed = spelling(n, bar["key"], seen)
                y = staff_y(n, letter, hand)
                notes.append((y, event, alter if changed else None))
            beam_beat = t // beat if notes and d in LEVEL else None
            if beam_beat is None or beam_beat != last_beat:
                runs.append([])
            last_beat = beam_beat
            runs[-1].append((t, d, notes))
    return columns[0], voices


def stem(run):
    ys = [y for _, _, notes in run for y, _, _ in notes]
    lo, hi = min(ys), max(ys)
    return (-1, lo - 3.35) if lo + hi > 0 else (1, hi + 3.35)


def staff_bounds(prepared):
    limits = {0: [-4, 4], 1: [-4, 4]}
    for _, voices in prepared:
        for hand, runs in voices.items():
            for run in runs:
                if not run[0][2]:
                    continue
                lo, hi = limits[hand]
                for _, _, notes in run:
                    for y, _, _ in notes:
                        lo, hi = min(lo, y - 1.8), max(hi, y + 1.8)
                if run[0][1] != 64:
                    _, tip = stem(run)
                    lo, hi = min(lo, tip - 0.5), max(hi, tip + 0.5)
                limits[hand] = lo, hi
    centers = {1: -limits[1][0], 0: limits[1][1] - limits[1][0] - limits[0][0] + 0.5}
    height = centers[0] + limits[0][1]
    return centers, round(height, 3)


def horizontal_positions(voices, units, left, right):
    """Fit adjacent short notes without losing cross-staff alignment."""
    ticks = sorted({t for runs in voices.values() for run in runs for t, _, _ in run})
    width = right - left
    gap = min(1.8, width / max(1, len(ticks) - 1))
    positions = {}
    previous = left - gap
    for i, t in enumerate(ticks):
        ideal = left + width * t / units
        latest = right - gap * (len(ticks) - 1 - i)
        previous = min(latest, max(previous + gap, ideal))
        positions[t] = previous
    return positions


def system(bars, prepared, aliases, last, bounds):
    positions, marks = {}, []
    centers, height = bounds
    width = 81
    top, bottom = centers[1] - 2, centers[0] + 2

    def glyph(code, x, y):
        marks.append([code, round(x, 3), y])

    def line(x, y, w, h):
        marks.append([0, round(x, 3), y, round(w, 3), h])

    for hand, center in centers.items():
        for i in range(-2, 3):
            line(0, center + i - 0.05, width, 0.1)
        glyph(0xE050 if hand else 0xE062, 0.65, center + (1 if hand else -1))
    line(0, top, 0.15, bottom - top)
    previous = None
    for index, bar in enumerate(bars):
        left = width * index / len(bars)
        right = width * (index + 1) / len(bars)
        line(right - 0.16, top, 0.16, bottom - top)
        if last and index == len(bars) - 1:
            line(right - 0.97, top, 0.17, bottom - top)
            line(right - 0.48, top, 0.48, bottom - top)
        num, den = bar["meter"]
        key = bar["key"]
        units, voices = prepared[index]
        columns = None
        for hand, center in centers.items():
            x = left + (4.25 if index == 0 else 0.8)
            if previous != (num, den, key):
                # Key signature order on the treble clef, shifted down for bass.
                sharps = (-2, -0.5, -2.5, -1, 0.5, -1.5, 0)
                flats = (0, -1.5, 0.5, -1, 1, -0.5, 1.5)
                old = previous[2] if previous else 0
                if old != key:
                    for v in (sharps if old > 0 else flats)[:abs(old)]:
                        glyph(0xE261, x, center + v + (1 - hand))
                        x += 1
                for v in (sharps if key > 0 else flats)[:abs(key)]:
                    glyph(0xE262 if key > 0 else 0xE260, x, center + v + (1 - hand))
                    x += 1.1
                digits = max(len(str(num)), len(str(den)))
                for value, y in ((num, center - 1), (den, center + 1)):
                    for j, digit in enumerate(str(value)):
                        glyph(0xE080 + int(digit), x + 0.3 + (j + (digits - len(str(value))) / 2) * 1.7, y)
                x += 1.7 * digits + 0.8
            if not voices[hand]:
                glyph(0xE4E3, (x + right) / 2 - 0.6, center - 1)
                continue
            # Both hands use the same horizontal time scale within a bar.
            if columns is None:
                margin = 1.95 if last and index == len(bars) - 1 else 1.2
                columns = horizontal_positions(voices, units, x + 2.15, right - margin)
            for beam in voices[hand]:
                t, d, group = beam[0]
                if not group:
                    cx = columns[t]
                    rest = 0xE4E3 if d == 64 else 0xE4E4 if d >= 32 else 0xE4E5 + LEVEL.get(d, 0)
                    glyph(rest, cx - 0.55, center - int(d == 64))
                    if d in DOTS:
                        glyph(0xE1E7, cx + 0.85, center - 0.5)
                    continue
                direction, relative_tip = stem(beam)
                up = direction < 0
                tip = center + relative_tip
                stems = []
                for t, dur, notes in beam:
                    cx = columns[t]
                    prior, shift, accidental_y = None, False, None
                    for y, event, accidental in notes:
                        shift = prior is not None and prior - y <= 0.5 and not shift
                        prior = y
                        xx = cx - direction * (1.03 if shift else 0)
                        yy = center + y
                        for row in range(3, int(abs(y)) + 1):
                            line(xx - 0.94, center + (row if y > 0 else -row) - 0.07, 1.88, 0.14)
                        if accidental is not None:
                            stagger = accidental_y is not None and accidental_y - y < 2.5
                            glyph(0xE261 + accidental, cx - (2.92 if stagger else 1.87), yy)
                            accidental_y = None if stagger else y
                        code = 0xE0A2 if dur == 64 else 0xE0A3 if dur >= 32 else 0xE0A4
                        glyph(code, xx - (0.84 if dur == 64 else 0.59), yy)
                        if dur in DOTS:
                            glyph(0xE1E7, xx + 0.87, yy - (0.5 if y == int(y) else 0))
                        positions[event["id"]] = (xx / width, yy / height)
                    if dur == 64:
                        continue
                    sx = cx - direction * 0.54
                    base = center + (notes[0][0] if up else notes[-1][0])
                    line(sx - 0.065, min(tip, base), 0.13, abs(tip - base))
                    level = LEVEL.get(dur, 0)
                    stems.append((sx, level))
                    if len(beam) == 1 and level:
                        glyph(0xE240 + (level - 1) * 2 + int(not up), sx - 0.06, tip)
                for k, (sx, level) in enumerate(stems):
                    for z in range(level if len(stems) > 1 else 0):
                        if k + 1 < len(stems) and stems[k + 1][1] > z:
                            end = stems[k + 1][0]
                        elif k and stems[k - 1][1] > z:
                            continue
                        else:
                            end = sx + (1.1 if not k else -1.1)
                        line(min(sx, end) - 0.065, tip - direction * z * 0.75 - (0 if up else 0.43),
                             abs(end - sx) + 0.13, 0.43)
        previous = (num, den, key)
    for bar in bars:
        for event in bar["notes"]:
            event["xy"] = positions[aliases[event["id"]]]
    return dict(at=[bar["at"] for bar in bars],
                meter=["%d/%d" % bar["meter"] for bar in bars],
                bpm=[bar["bpm"] for bar in bars],
                width=width, height=height, marks=marks)


def layout(song):
    systems = []
    count = 0
    # Keep staff lines aligned across a wipe. For extreme cross-staff spans
    # avoid shrinking the entire song to accommodate one exceptional page.
    aliases = {}
    prepared = [prepare(bar, song.ppq, aliases) for bar in song.bars]
    bounds = staff_bounds(prepared)
    for i in range(0, len(song.bars), 2):
        bars = song.bars[i:i+2]
        pair = prepared[i:i+2]
        page = system(bars, pair, aliases, i + 2 >= len(song.bars),
                      bounds if bounds[1] <= 25 else staff_bounds(pair))
        count += len(page["marks"])
        if count > 100000:
            raise ValueError("谱面过密")
        systems.append(page)
    return systems
