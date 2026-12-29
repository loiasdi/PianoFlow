"""Quantized display score only. Playback always uses original performance time."""

from collections import defaultdict
from itertools import groupby
import re
import numpy as np
import io

# Use the coarsest grid that separates the played onsets in a bar.
# A common MusicXML divisions value keeps both staves and backup aligned.
DIV = 16
TYPES = {
    64: "whole",
    48: "half",
    32: "half",
    24: "quarter",
    16: "quarter",
    12: "eighth",
    8: "eighth",
    6: "16th",
    4: "16th",
    3: "32nd",
    2: "32nd",
    1: "64th",
}


def grid(bar, ppq):
    """Quantize each attack once, sharing its column across both staves."""
    anchors, ticks, pitches = [], {}, set()
    # song.read orders events by tick. A repeated key starts a new attack
    # for the entire timestamp, even inside the chord tolerance.
    for tick, batch in groupby(bar["notes"], key=lambda e: e["tick"]):
        keys = {e["pitch"] for e in batch}
        if not anchors or tick - anchors[-1] > ppq / 24 or keys & pitches:
            anchors.append(tick)
            pitches.clear()
        pitches.update(keys)
        ticks[tick] = len(anchors) - 1
    for scale in (4, 8, 16):
        length = max(1, round((bar["end"] - bar["start"]) * scale / ppq))
        pos = [min(length - 1, round((t - bar["start"]) * scale / ppq)) for t in anchors]
        if (
            len(set(pos)) == len(anchors)
            and (bar["end"] - bar["start"]) * scale % ppq == 0
        ):
            break
    # Even on the finest grid, a pair of attacks can round to the same
    # slot. Keep their order if the measure has room, including at its end.
    if len(anchors) <= length:
        previous = -1
        for i, column in enumerate(pos):
            previous = min(length - len(pos) + i, max(previous + 1, column))
            pos[i] = previous
    step = DIV // scale
    return length * step, step, {tick: pos[i] * step for tick, i in ticks.items()}


def spelling(n, key, seen):
    names = (
        "C Db D Eb E F Gb G Ab A Bb B"
        if key < 0
        else (
            "C C# D D# E F F# G G# A Bb B"
            if key == 0
            else "C C# D D# E F F# G G# A A# B"
        )
    )
    name = names.split()[n % 12]
    letter = name[0]
    default = int(letter in "FCGDAEB"[: max(0, key)]) - int(
        letter in "BEADGCF"[: max(0, -key)]
    )
    value = {"#": 1, "b": -1, "": 0}[name[1:]]
    pos = (letter, n // 12)
    prev = seen.get(pos, default)
    seen[pos] = value
    return letter, value, prev != value


def accidental(n, key, seen):
    letter, value, changed = spelling(n, key, seen)
    symbol = {1: "sharp", -1: "flat", 0: "natural"}[value]
    printed = f"<accidental>{symbol}</accidental>" if changed else ""
    alter = f"<alter>{value}</alter>" if value else ""
    return letter, alter, printed


def rhythm(b, ppq, columns, hand, aliases):
    """One quantized voice; keep the original events and timing untouched."""
    units, step, positions = columns
    groups = defaultdict(dict)
    for e in b["notes"]:
        if e["hand"] != hand:
            continue
        g = groups[positions[e["tick"]]]
        root = g.setdefault(e["pitch"], e)
        aliases[e["id"]] = root["id"]
    if not groups:
        return []
    ticks = sorted(set(groups) | {0, units})
    items = []
    for t, nxt in zip(ticks, ticks[1:]):
        g = groups[t]
        left = nxt - t
        if g:
            span = step * round(
                max(e["stop"] - e["tick"] for e in g.values())
                * DIV
                / (ppq * step)
            )
            # Rounding already absorbs small release offsets. Do not fill
            # an entire extra subdivision (e.g. a 16th followed by a rest).
            d = max(k for k in TYPES if k <= min(left, max(step, span)))
            items.append((t, d, g))
            left -= d
        while left:
            d = max(k for k in TYPES if k <= left)
            items.append((nxt - left, d, {}))
            left -= d
    return items


def xml(bars, ppq, last):
    out = [
        '<?xml version="1.0" encoding="UTF-8"?><score-partwise version="4.0"><part-list><score-part id="P1"><part-name></part-name></score-part></part-list><part id="P1">'
    ]
    aliases = {}
    prev = None
    for i, b in enumerate(bars):
        num, den = b["meter"]
        columns = grid(b, ppq)
        units = columns[0]
        key = b["key"]
        out.append(f'<measure number="{i+1}">')
        if prev != (num, den, key):
            out.append(
                f"<attributes><divisions>{DIV}</divisions><key><fifths>{key}</fifths></key><time><beats>{num}</beats><beat-type>{den}</beat-type></time><staves>2</staves>"
            )
            if not i:
                out.append(
                    '<clef number="1"><sign>G</sign><line>2</line></clef><clef number="2"><sign>F</sign><line>4</line></clef>'
                )
            out.append("</attributes>")
            prev = (num, den, key)
        for staff in (1, 2):
            if staff == 2:
                out.append(f"<backup><duration>{units}</duration></backup>")
            seen = {}
            items = rhythm(b, ppq, columns, 2 - staff, aliases)
            if not items:
                out.append(
                    f'<note><rest measure="yes"/><duration>{units}</duration><voice>{staff}</voice><staff>{staff}</staff></note>'
                )
                continue
            for j, (t, d, g) in enumerate(items):
                group = 24 if den == 8 and num % 3 == 0 else 16

                def connects(z, level):
                    if not 0 <= z < len(items):
                        return False
                    ot, od, og = items[z]
                    return og and od <= level and t // group == ot // group

                beam = ""
                if d <= 12 and g:
                    for lev, cap in [(1, 12), (2, 6), (3, 3), (4, 1)]:
                        if d > cap:
                            continue
                        a = connects(j - 1, cap)
                        z = connects(j + 1, cap)
                        if a or z:
                            beam += (
                                f'<beam number="{lev}">'
                                + ("continue" if a and z else "begin" if z else "end")
                                + "</beam>"
                            )
                for l, n in enumerate(sorted(g) or [None]):
                    printed = ""
                    if n is None:
                        out.append("<note><rest/>")
                    else:
                        name, alt, printed = accidental(n, key, seen)
                        out.append(
                            f'<note id="{g[n]["id"]}">'
                            + ("<chord/>" if l else "")
                            + f"<pitch><step>{name[0]}</step>{alt}<octave>{n//12-1}</octave></pitch>"
                        )
                    dot = "<dot/>" if d in (3, 6, 12, 24, 48) else ""
                    out.append(
                        f"<duration>{d}</duration><voice>{staff}</voice><type>{TYPES[d]}</type>{dot}{printed}<staff>{staff}</staff>"
                        + ("" if l else beam)
                        + "</note>"
                    )
        if last and i == len(bars) - 1:
            out.append(
                '<barline location="right"><bar-style>light-heavy</bar-style></barline>'
            )
        out.append("</measure>")
    return "".join(out) + "</part></score-partwise>", aliases


class Score:
    def __init__(self, song):
        import verovio

        self.song = song
        self.tk = verovio.toolkit()
        self.tk.setOptions(
            dict(
                pageWidth=3200,
                pageHeight=1200,
                adjustPageHeight=True,
                footer="none",
                header="none",
                breaks="none",
                spacingLinear=1.0,
                spacingNonLinear=0.46,
                spacingStaff=9,
                scale=50,
                svgViewBox=True,
                noJustification=False,
                mnumInterval=0,
            )
        )

    def page(self, p):
        import resvg_py
        from PIL import Image

        bars = self.song.bars[p * 2 : p * 2 + 2]
        src, aliases = xml(bars, self.song.ppq, p == len(self.song.pages) - 1)
        if not self.tk.loadData(src):
            raise ValueError(f"无法排版第 {p+1} 页")
        s = self.tk.renderToSVG(1)
        s = re.sub(r'<g [^>]*class="mNum autogenerated".*?</g>', "", s, flags=re.S)
        w, h = map(
            int,
            re.search(
                r'class="definition-scale".*?viewBox="0 0 (\d+) (\d+)"', s
            ).groups(),
        )
        width = min(5500, max(2000, w // 4))
        alpha = Image.open(
            io.BytesIO(resvg_py.svg_to_bytes(svg_string=s, width=width))
        ).getchannel("A")
        x, y, xr, yr = alpha.point(lambda c: 255 if c > 10 else 0).getbbox()
        ww, hh = xr - x, yr - y
        a = np.asarray(alpha)
        pad = round(ww * 0.006)
        x0 = max(0, x - 5)
        x1 = min(width, x + ww + 5)
        y0 = max(0, y - pad)
        y1 = min(len(a), y + hh + pad)
        coords = {}
        for name, xx, yy in re.findall(
            r'<g id="(pf\d+)" class="note">\s*<g class="notehead">\s*<use [^>]*?translate\(([-\d.]+), ([-\d.]+)\)',
            s,
        ):
            coords[name] = (
                ((float(xx) + 613) * width / w - x0) / (x1 - x0),
                ((float(yy) + 500) * width / w - y0) / (y1 - y0),
            )
        missing = set(aliases.values()) - set(coords)
        if missing:
            raise ValueError(f"第 {p+1} 页的谱面缺少 {len(missing)} 个音符坐标")
        # Avoid stretching a one-measure closing system across the entire frame.
        image = a[y0:y1, x0:x1]
        extra = max(0, round((image.shape[0] * 4.35 - image.shape[1]) / 2))
        for bar in bars:
            for e in bar["notes"]:
                xx, yy = coords[aliases[e["id"]]]
                e["xy"] = (
                    (xx * image.shape[1] + extra) / (image.shape[1] + 2 * extra),
                    yy,
                )
        return np.pad(image, ((0, 0), (extra, extra))) if extra else image
