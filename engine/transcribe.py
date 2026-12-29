"""Local piano transcription. 10s windows, central splices, unquantized event time."""

from pathlib import Path
import math, tempfile
import mido
import numpy as np
from decoder.utilities import RegressionPostProcessor
from song import read

ROOT = Path(__file__).resolve().parent


def decode(src):
    import subprocess
    cmd = [
        "ffmpeg",
        "-nostdin",
        "-v",
        "error",
        "-xerror",
        "-protocol_whitelist",
        "file,pipe",
        "-i",
        str(src),
        "-map",
        "0:a:0",
        "-t",
        "1801",
        "-vn",
        "-ac",
        "2",
        "-ar",
        "16000",
        "-f",
        "f32le",
        "-",
    ]
    job = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    a = np.frombuffer(job.stdout, "<f4").reshape(-1, 2)
    if job.returncode or not len(a) or not np.isfinite(a).all():
        raise ValueError("无法解码，请换用完整的 WAV、MP3、M4A 或 FLAC 音频。")
    if len(a) > 1800 * 16000:
        raise ValueError("单次最多识别 30 分钟，请先拆分录音。")
    peak = np.max(np.abs(a))
    if peak < 1e-5:
        raise ValueError("音频接近静音，请检查录音。")
    return a * min(12.0, 0.90 / peak)


def tempo(notes):
    # Score subdivision candidates and prefer a plausible quarter-note rate.
    if len(notes) < 8:
        return 120
    pos = np.array([n[0] for n in notes])
    vel = np.array([n[3] for n in notes], float)
    hist = np.zeros(round(pos[-1] * 200) + 5)
    np.maximum.at(hist, np.rint(pos * 200).astype(int), vel)
    n = 1 << (len(hist) * 2 - 1).bit_length()
    c = np.fft.irfft(np.abs(np.fft.rfft(hist, n)) ** 2, n)[:1600]
    c[:10] = 0
    c = np.convolve(c, np.exp(-0.5 * (np.arange(-14, 15) / 4) ** 2), "same")
    bpm = np.arange(66, 181)
    period = 12000 / bpm
    s = sum(
        np.interp(period * i, np.arange(len(c)), c, right=0) * w
        for i, w in [(1, 1), (0.5, 0.54), (2, 0.77), (3, 0.50), (4, 0.52), (1.5, 0.28)]
    )
    return (
        int(bpm[(s * np.exp(-0.18 * np.log2(bpm / 112) ** 2)).argmax()])
        if max(s) > 0
        else 120
    )


def align(session, x, steps, frames):
    # Invert small transpositions on both the time and pitch axes before voting.
    from scipy.signal import resample_poly
    from fractions import Fraction

    ratio = Fraction(2 ** (-steps / 12)).limit_denominator(512)
    if steps:
        x = resample_poly(x, ratio.numerator, ratio.denominator).astype("f")
    x = np.pad(x, (0, 160000))
    r = float(ratio)
    offset = 0
    carry = None
    index = 0
    while offset < frames:
        count = min(500, frames - offset)
        pos = np.arange(offset, offset + count) * r
        while carry is None or pos[-1] + 1 >= start + len(carry[0]):
            vals = session.run(
                None, {"audio": x[None, index * 80000 : index * 80000 + 160000]}
            )
            lo = 250 if index else 0
            if carry is None:
                start = 0
                carry = [a[0, lo:750] for a in vals]
            else:
                carry = [np.concatenate((b, a[0, lo:750])) for a, b in zip(vals, carry)]
            index += 1
        u = pos - start
        j = u.astype(int)
        v = (u - j).astype("f")[:, None]
        result = []
        for a in carry:
            z = a[j] * (1 - v) + a[j + 1] * v
            if steps and z.shape[1] == 88:
                z = np.roll(z, -steps, axis=1)
                if steps < 0:
                    z[:, :-steps] = 0
                else:
                    z[:, -steps:] = 0
            result.append(z)
        yield result
        start += j[-1]
        carry = [a[j[-1] :] for a in carry]
        offset += count


def infer(a, update, sensitivity):
    import onnxruntime as rt

    rt.disable_telemetry_events()
    opts = rt.SessionOptions()
    opts.intra_op_num_threads = 4
    opts.inter_op_num_threads = 1
    opts.add_session_config_entry("session.intra_op.allow_spinning", "0")
    path = ROOT / "piano.onnx"
    if not path.is_file():
        raise ValueError("缺少 piano.onnx。源码构建请按 README 配置转录模型；也可直接导入 MIDI。")
    session = rt.InferenceSession(str(path), opts, providers=["CPUExecutionProvider"])
    keys = [o.name for o in session.get_outputs()]
    duration = len(a) / 16000
    th = [0.19, 0.208, 0.145][sensitivity]
    post = RegressionPostProcessor(100, 88, th, 0.3, 0.1, 0.2)
    frames = math.ceil(len(a) / 160) + 100
    mid = a.mean(axis=1)
    if np.max(abs(mid)) < 0.02 * np.max(abs(a)):
        mid = a[:, 0].copy()
    x = np.pad(mid, (8000, 0))
    passes = [(align(session, x, 0, frames), 2)]
    if sensitivity:
        for step in [-2, 2, -5, -7]:
            passes.append((align(session, x * 0.45, step, frames), 1))
        if np.max(abs(a[:160000, 0] - a[:160000, 1])) > 0.001:
            for ch in [0, 1]:
                passes.append(
                    (align(session, np.pad(a[:, ch], (8000, 0)), 0, frames), 1)
                )
    notes, pedals = collect(passes, keys, post, frames, duration, update)
    if not notes:
        raise ValueError("没有识别到钢琴音符。请换用清晰的钢琴独奏，或试试「捕捉弱音」。")
    return notes, pedals


def collect(passes, keys, post, frames, duration, update):
    """Same splice, note and pedal rules for desktop and native iOS inference."""
    windows = math.ceil(frames / 500)
    notes = []
    pedals = []
    buf = []
    base = 0
    for j in range(windows):
        total = sum(w for _, w in passes)
        mixed = {}
        for i, (stream, w) in enumerate(passes):
            update(
                0.06 + 0.87 * (j + i / len(passes)) / windows,
                f"离线识别 · 第 {j+1}/{windows} 段 · {i+1}/{len(passes)} 遍",
            )
            for k, v in zip(keys, next(stream)):
                mixed[k] = mixed.get(k, 0) + v * (w / total)
        buf.append(mixed)
        # Bound postprocessing memory on long recordings, retaining 8s of context.
        final = j + 1 == windows
        if not final and len(buf) < 12:
            continue
        outputs = {k: np.concatenate([b[k] for b in buf]) for k in keys}
        size = len(outputs[keys[0]])
        threshold = 0 if not base else 100
        end = size if final else size - 700
        ns, ps = post.output_dict_to_midi_events(outputs)
        for e in ns:
            fc = float(e["onset_time"]) * 100
            if not threshold <= fc < end:
                continue
            t = (base + fc) / 100 - 0.5
            stop = base / 100 + float(e["offset_time"]) - 0.5
            if t < -0.038 or t >= duration - 0.012:
                continue
            pitch = e["midi_note"]
            v = e["velocity"]
            idx = round(fc)
            col = pitch - 21
            confidence = outputs["reg_onset_output"][idx, col]
            if stop - t < 0.027 and confidence < 0.48:
                continue
            if v < 14 and confidence < 0.44:
                continue
            notes.append(
                [
                    max(0, t),
                    min(duration, max(t + 0.047, stop)),
                    pitch,
                    min(127, max(8, v)),
                    float(confidence),
                ]
            )
        # Derive pedal intervals after splicing so even held pedals can span chunks.
        pedals.extend(outputs["pedal_frame_output"][threshold:end, 0].tolist())
        if not final:
            buf = [{k: outputs[k][-800:].copy() for k in keys}]
            base += size - 800
    cleaned = []
    last = {}
    for e in sorted(notes):
        t, stop, n, v, conf = e
        prev = last.get(n)
        if prev:
            gap = t - prev[0]
            if gap < 0.05 or (gap < 0.16 and conf < 0.31 and v < prev[3] * 0.68):
                prev[1] = max(prev[1], stop)
                continue
            prev[1] = min(prev[1], t - 0.008)
        last[n] = e
        cleaned.append(e)
    intervals = []
    down = None
    for i, v in enumerate(pedals):
        t = max(0, i / 100 - 0.5)
        if t >= duration:
            break
        if down is None and v > 0.57:
            down = t
        elif down is not None and v < 0.38:
            if t - down > 0.07:
                intervals.append((down, t))
            down = None
    if down is not None and duration - down > 0.07:
        intervals.append((down, duration))
    return cleaned, intervals


def add_track(m, name, events, end):
    tr = m.add_track(name)
    last = 0
    for t, priority, msg in sorted(events, key=lambda e: e[:2]):
        tr.append(msg.copy(time=t - last))
        last = t
    tr.append(mido.MetaMessage("end_of_track", time=max(0, end - last)))


def transcribe(src, dst, update, sensitivity):
    update(0.01, "解码本地音频")
    a = decode(src)
    duration = len(a) / 16000
    update(0.04, "加载内置钢琴模型")
    notes, pedals = infer(a, update, sensitivity)
    update(0.94, "整理重复音、力度与延音踏板")
    write_transcription(dst, duration, notes, pedals, update)


def write_transcription(dst, duration, notes, pedals, update, *, pcm_samples=None):
    bpm = tempo(notes)
    m = mido.MidiFile(type=0, ticks_per_beat=960)
    us = mido.bpm2tempo(bpm)

    def tick(t):
        return round(t * 960000000 / us)

    tr = [
        (0, -2, mido.MetaMessage("set_tempo", tempo=us)),
        (0, -1, mido.MetaMessage("time_signature", numerator=4, denominator=4)),
    ]
    if pcm_samples is not None:
        # Preserve exact timing through the mobile library's MIDI-only copy.
        tr.append((0, -1, mido.MetaMessage("marker", text=f"PianoFlow:pcm16k={pcm_samples}")))
    for t, off, n, v, _ in notes:
        tr.extend(
            [
                (tick(t), 2, mido.Message("note_on", note=n, velocity=v)),
                (
                    max(tick(t) + 1, tick(off)),
                    0,
                    mido.Message("note_off", note=n, velocity=0),
                ),
            ]
        )
    for t, off in pedals:
        for k, val in [(t, 127), (off, 0)]:
            tr.append(
                (tick(k), 1, mido.Message("control_change", control=64, value=val))
            )
    add_track(m, "PianoFlow AI", tr, tick(duration))
    update(0.98, "分配左右手与音符")
    with tempfile.TemporaryDirectory(dir=dst.parent) as d:
        tmp = Path(d) / "take.mid"
        m.save(tmp)
        read(tmp, synced=True)
        tmp.replace(dst)


def export_midi(src, dst, song):
    # Preserve tick timing, tempo, meter & key changes, reassign channels and pedal.
    orig = mido.MidiFile(src)
    m = mido.MidiFile(type=1, ticks_per_beat=song.ppq)
    tracks = [[], []]
    end = 0
    channels = {}
    for e in song.events:
        h = e["hand"]
        channels.setdefault(e["channel"], set()).add(h)
        for t, v in [(e["tick"], e["velocity"]), (max(e["stop"], e["tick"] + 1), 0)]:
            tracks[h].append(
                (
                    t,
                    2 if v else 0,
                    mido.Message(
                        "note_on" if v else "note_off",
                        channel=h,
                        note=e["pitch"],
                        velocity=v,
                    ),
                )
            )
    # A previous two-hand export already mirrored the same pedal onto both
    # channels. Re-splitting must not multiply those CC64 events on each save.
    seen_pedals = {}
    for tr in orig.tracks:
        t = 0
        for msg in tr:
            t += msg.time
            if msg.type in ["set_tempo", "time_signature", "key_signature"]:
                tracks[0].append((t, -1, msg))
            if msg.type == "control_change" and msg.control == 64:
                for h in channels.get(msg.channel, ()):
                    key = (h, t)
                    if seen_pedals.get(key) != msg.value:
                        seen_pedals[key] = msg.value
                        tracks[h].append((t, 1, msg.copy(channel=h)))
        end = max(end, t)
    for h, name in enumerate(["Piano - Left Hand", "Piano - Right Hand"]):
        add_track(m, name, tracks[h], end)
    with tempfile.TemporaryDirectory(dir=dst.parent, prefix=".pianoflow-") as d:
        p = Path(d) / "hands.mid"
        m.save(p)
        p.replace(dst)
