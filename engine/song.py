"""Read a Standard MIDI file without quantizing its performance clock."""

from bisect import bisect_right
from collections import defaultdict, deque
from io import BytesIO
from itertools import groupby
from statistics import median
from pathlib import Path
from types import SimpleNamespace
import mido

LEAD = 0.34
MAX_SPAN = 9.0  # White-key units, up to a tenth with thumb and pinky.


def onset_groups(events, window):
    """Share chord boundaries between voice separation and grip planning.

    A second attack on a key is always a new stroke. The extended tolerance
    for transcribed audio must not swallow an already released short note.
    """
    group = []
    seen = set()
    first_release = float("inf")
    # Decide the boundary for the whole timestamp. Splitting inside it
    # can give the last note of the old grip zero time before the new one.
    for at, attacks in groupby(events, key=lambda e: e["at"]):
        batch = list(attacks)
        if group and (
            at - group[0]["at"] > window
            or any(e["pitch"] in seen for e in batch)
            or (at - group[0]["at"] > 0.024 and at >= first_release)
        ):
            yield group
            group = []
            seen.clear()
            first_release = float("inf")
        for e in batch:
            first_release = min(first_release, e["off"])
            group.append(e)
            seen.add(e["pitch"])
    if group:
        yield group


def X(n):
    return (n // 12 - 5) * 7 + (0, 0.44, 1, 1.56, 2, 3, 3.42, 4, 4.5, 5, 5.58, 6)[
        n % 12
    ]


def black(n):
    return n % 12 in (1, 3, 6, 8, 10)


def slot(n):
    return 8 + 2 * (int(X(n) // 1) + 25) + int(black(n))


def read(path, split=0, track=-1, synced=False, *, max_events=80000, max_bars=3000):
    # The mobile importer supplies an already validated, normalized SMF stream.
    stream = isinstance(path, BytesIO)
    if (path.getbuffer().nbytes if stream else Path(path).stat().st_size) > 12_000_000:
        raise ValueError("MIDI 文件超过 12 MB，请先导出钢琴声部。")
    try:
        mid = mido.MidiFile(file=path) if stream else mido.MidiFile(path)
    except Exception as ex:
        raise ValueError(
            "无法读取标准 MIDI，请检查文件是否完整，而不是重命名的音频。"
        ) from ex
    ppq = mid.ticks_per_beat
    if mid.type == 2 or ppq <= 0:
        raise ValueError("请使用 PPQN 时间基准的 MIDI 格式 0 或 1。")
    # Only mobile auto-detection opts in. A normal MIDI gets the usual
    # lead/tail; an embedded take already includes the source's silences.
    take_duration = None
    if synced is None:
        if mid.type == 0 and len(mid.tracks) == 1:
            for msg in mid.tracks[0][:6]:
                if msg.type == "marker" and msg.text.startswith("PianoFlow:pcm16k="):
                    raw = msg.text.split("=", 1)[1]
                    if len(raw) <= 8 and raw.isascii() and raw.isdecimal() and 0 < int(raw) <= 28800000:
                        take_duration = int(raw) / 16000
                    break
        synced = take_duration is not None
    tempo = {0: 500000}
    sig = {0: (4, 4)}
    keys = {0: 0}
    notes = []
    pedals = defaultdict(dict)
    end = 0
    skipped = 0
    for i, tr in enumerate(mid.tracks):
        t = 0
        on = defaultdict(deque)
        for m in tr:
            t += m.time
            if m.type == "set_tempo":
                tempo[t] = m.tempo
            if m.type == "time_signature":
                sig[t] = (m.numerator, m.denominator)
            if m.type == "key_signature":
                names = (
                    "Cb Gb Db Ab Eb Bb F C G D A E B F# C#".split()
                    if not m.key.endswith("m")
                    else "Abm Ebm Bbm Fm Cm Gm Dm Am Em Bm F#m C#m G#m D#m A#m".split()
                )
                if m.key in names:
                    keys[t] = names.index(m.key) - 7
            if m.type == "control_change" and m.control == 64:
                pedals[m.channel][t] = m.value >= 64
            if m.type not in ("note_off", "note_on") or m.channel == 9:
                continue
            k = m.channel, m.note
            if m.type == "note_on" and m.velocity:
                if not 21 <= m.note <= 108:
                    skipped += 1
                    continue
                e = dict(
                    tick=t,
                    pitch=m.note,
                    velocity=m.velocity,
                    track=i,
                    channel=m.channel,
                )
                notes.append(e)
                on[k].append(e)
            elif on[k]:
                on[k].popleft()["stop"] = t
        end = max(end, t)
        for q in on.values():
            for e in q:
                e["stop"] = min(t, e["tick"] + ppq)
    if not notes:
        raise ValueError("没有可演奏的音符（忽略鼓通道，范围 A0–C8）。")
    if len(notes) > 80000:
        raise ValueError("音符超过 8 万，请先拆分 MIDI。")
    if min(tempo.values()) <= 0:
        raise ValueError("无效 MIDI 速度。")
    starts = sorted(tempo)
    seconds = [0.0 if synced else LEAD]
    for a, b in zip(starts, starts[1:]):
        seconds.append(seconds[-1] + (b - a) * tempo[a] / (ppq * 1e6))

    def sec(t):
        j = bisect_right(starts, t) - 1
        u = starts[j]
        return seconds[j] + (t - u) * tempo[u] / (ppq * 1e6)

    pt = {c: sorted(d) for c, d in pedals.items()}
    ups = {c: [t for t in pt[c] if not d[t]] for c, d in pedals.items()}
    tracks = defaultdict(list)
    for e in notes:
        tracks[e["track"]].append(e["pitch"])
    details = [
        dict(index=i, name=mid.tracks[i].name.strip() or "未命名", count=len(ns))
        for i, ns in tracks.items()
    ]
    if track >= 0:
        notes = [e for e in notes if e["track"] == track]
    if not notes:
        raise ValueError("所选轨道没有可演奏音符。")
    notes.sort(key=lambda e: (e["tick"], e["pitch"], -e["velocity"]))
    events = []
    last = {}
    dupes = 0
    for e in notes:
        n, t, c = e["pitch"], e["tick"], e["channel"]
        at = sec(t)
        off = max(at + 0.018, sec(e["stop"]))
        sustain = off
        if c in pt:
            j = bisect_right(pt[c], e["stop"]) - 1
            if j >= 0 and pedals[c][pt[c][j]]:
                l = bisect_right(ups[c], e["stop"])
                sustain = max(
                    off, min(off + 8, sec(ups[c][l] if l < len(ups[c]) else end))
                )
        prev = last.get(n)
        if prev:
            gap = at - prev["at"]
            if gap < 0.009:
                prev["velocity"] = max(prev["velocity"], e["velocity"])
                prev["off"] = max(prev["off"], off)
                prev["sound"] = max(prev["sound"], sustain)
                dupes += 1
                continue
            prev["off"] = min(prev["off"], at - min(0.036, gap * 0.23))
            prev["sound"] = min(prev["sound"], at + 0.09)
        e.update(at=at, off=off, sound=sustain, id="pf" + str(len(events)))
        events.append(e)
        # Count only playable events after track filtering and deduplication.
        if len(events) > max_events:
            raise ValueError(f"超过 {max_events} 个音符，请先拆分文件。")
        last[n] = e
    duration = max(e["sound"] for e in events) + 1.25
    if synced:
        duration = max(sec(end), events[-1]["at"] + 0.001)
        if take_duration is not None and abs(take_duration - duration) <= 0.002:
            duration = max(take_duration, events[-1]["at"] + 0.001)
    if duration > 1800.01:
        raise ValueError("单次导出上限 30 分钟，请先分段。")
    warnings = []
    if len(tracks) > 2 and track < 0:
        warnings.append("多轨合并为钢琴，可选择单轨")
    if skipped:
        warnings.append(f"已忽略 {skipped} 个超出琴键范围的音")
    if dupes:
        warnings.append(f"合并 {dupes} 个重叠同音")
    # Split bars exactly at meter changes; never round the audio clock to the score grid.
    meters = sorted(sig)
    keytimes = sorted(keys)
    bars = []
    pos = 0
    mx = events[-1]["tick"]
    while pos <= mx:
        mi = bisect_right(meters, pos)
        num, den = sig[meters[mi - 1]]
        if not 1 <= num <= 32 or den > 32:
            raise ValueError("不支持该拍号，请导出常用拍号的 MIDI。")
        nxt = pos + max(1, round(ppq * num * 4 / den))
        if mi < len(meters):
            nxt = min(nxt, meters[mi])
        bars.append(
            dict(
                start=pos,
                end=nxt,
                meter=(num, den),
                key=keys[keytimes[bisect_right(keytimes, pos) - 1]],
                at=sec(pos),
                bpm=round(6e7 / tempo[starts[bisect_right(starts, pos) - 1]]),
                notes=[],
            )
        )
        pos = nxt
        if len(bars) > max_bars:
            raise ValueError(f"超过 {max_bars} 小节，请先拆分文件。")
    # Do not plan voices until the selected song fits the caller's limits.
    mode = "乐句重分手" if split < 0 else "乐句分手"
    labels = None
    if split == 0:
        for field in ("track", "channel"):
            v = defaultdict(list)
            for e in events:
                v[e[field]].append(e["pitch"])
            if len(v) == 2:
                a, b = sorted(v, key=lambda k: median(v[k]))
                if median(v[b]) - median(v[a]) >= 5:
                    labels = {a: 0, b: 1}
                    mode = "双轨分手" if field == "track" else "双通道分手"
                    break
    # An audio onset can be smeared across several model frames. Keep the
    # tighter MIDI tolerance for intentional, precisely timed fast passages.
    groups = list(onset_groups(events, 0.046 if synced else 0.024))
    if labels:
        for e in events:
            e["hand"] = labels[e[field]]
    elif split > 0:
        for e in events:
            e["hand"] = int(e["pitch"] >= split)
        mode = f"分界音 {split}"
    else:
        from voices import separate

        separate(events, groups)
    m = 0
    for e in events:
        while e["tick"] >= bars[m]["end"]:
            m += 1
        e["bar"] = m
        e["page"] = m // 2
        bars[m]["notes"].append(e)
    summary = dict(
        tracks=details,
        mode=mode,
        duration=duration,
        count=len(events),
        bars=len(bars),
        bpm=round(6e7 / tempo[0]),
        meter="%d/%d" % bars[0]["meter"],
        warnings=warnings,
    )
    return SimpleNamespace(
        events=events,
        groups=groups,
        bars=bars,
        ppq=ppq,
        duration=duration,
        summary=summary,
        pages=[b["at"] for b in bars[::2]],
        beat=tempo[0] / 1e6,
    )
