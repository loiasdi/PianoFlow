import subprocess, wave
import numpy as np
from scipy import signal
from functools import lru_cache

SR = 44100


@lru_cache(32)
def sample(n):
    root = max(36, min(81, round(n / 3) * 3))
    label = ["C", "Ds", "Fs", "A"][root % 12 // 3] + str(root // 12 - 1)
    raw = subprocess.check_output(
        [
            "ffmpeg",
            "-nostdin",
            "-loglevel",
            "error",
            "-i",
            f"samples/{label}.mp3",
            "-t",
            "10",
            "-f",
            "f32le",
            "-ac",
            "2",
            "-ar",
            str(SR),
            "-",
        ]
    )
    a = np.frombuffer(raw, "<f4").reshape(-1, 2)
    edge = np.where(abs(a).max(1) > abs(a).max() * 0.012)[0][0]
    a = a[max(0, edge - 140) :]
    a = a / np.sqrt((a[:12000] ** 2).mean())
    speed = 2 ** ((n - root) / 12)
    idx = np.arange(0, min(len(a) - 1, 9 * SR * speed), speed)
    b = np.column_stack(
        [np.interp(idx, np.arange(len(a)), a[:, j]) for j in (0, 1)]
    ).astype("f")
    b[:44] *= np.linspace(0, 1, 44)[:, None]
    tail = min(4000, len(b))
    b[-tail:] *= np.linspace(1, 0, tail)[:, None]
    return b


def audio(song, duration, path):
    # Bounded memory even for long performances. Store only the current block and its tails.
    sr = SR
    rng = np.random.default_rng(11)
    t = np.arange(sr * 2) / sr
    ir = []
    for j in [0, 1]:
        a = (
            signal.sosfilt(
                signal.butter(2, 4900, fs=sr, output="sos"), rng.normal(size=len(t))
            )
            * np.exp(-4 * t)
            * (t > 0.026)
        )
        ir.append((a * 0.19 / np.linalg.norm(a)).astype("f"))
    count = round(sr * duration)
    block = sr * 10
    mix = np.zeros((block + sr * 9, 2), "f")
    wet = np.zeros((2 * sr, 2), "f")
    i = 0
    level = 1e-4
    temp = path.with_suffix(".raw")
    with temp.open("wb") as f:
        for start in range(0, count, block):
            size = min(block, count - start)
            while i < len(song.events):
                e = song.events[i]
                st = round(e["at"] * sr) - start
                if st >= size:
                    break
                i += 1
                n = e["pitch"]
                a = sample(n)
                hold = e["sound"] - e["at"]
                length = min(len(a), int((hold + 1.25) * sr), count - start - st)
                t = np.arange(length, dtype="f") / sr
                env = (
                    np.exp(-np.maximum(0, t - hold) * 6.8)
                    * (e["velocity"] / 74) ** 1.55
                    * (0.81 if not e["hand"] else 1)
                )
                pan = (n - 59) * 0.008
                mix[st : st + length] += (
                    a[:length] * env[:, None] * np.array([1 - pan, 1 + pan], dtype="f")
                )
            for j in range(2):
                reverb = signal.oaconvolve(mix[:size, j], ir[j])
                reverb[: len(wet)] += wet[: len(reverb), j]
                wet[:-1, j] = reverb[size:]
                mix[:size, j] += reverb[:size]
            fade = min(sr // 2, count)
            mix[:size] *= (
                np.clip((count - start - np.arange(size) - 1) / fade, 0, 1)[:, None]
                ** 1.5
            )
            level = max(level, float(abs(mix[:size]).max()))
            mix[:size].tofile(f)
            mix[: sr * 9] = mix[block:]
            mix[sr * 9 :] = 0
    with wave.open(str(path), "wb") as f, temp.open("rb") as source:
        f.setparams((2, 2, sr, 0, "NONE", "NONE"))
        while True:
            chunk = np.fromfile(source, "<f4", block * 2)
            if not chunk.size:
                break
            f.writeframes(
                (np.tanh(chunk * (1.55 / level)) * 32000).astype("<i2").tobytes()
            )
    temp.unlink()
