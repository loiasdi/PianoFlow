"""Stream 16 kHz mono Float32 PCM through the native, fixed-shape ONNX session."""
import math
from pathlib import Path

import numpy as np
from transcribe import RegressionPostProcessor, collect, write_transcription

KEYS = ("reg_onset_output", "reg_offset_output", "frame_output", "velocity_output",
        "reg_pedal_onset_output", "reg_pedal_offset_output", "pedal_frame_output")


def windows(source, gain, frames, run):
    # At 100 Hz retain [0,750) from the first window, then the middle
    # five seconds from each successor. Align to desktop's 500 ms lead.
    carry = None
    offset = 0
    index = 0
    while offset < frames:
        count = min(500, frames - offset)
        if carry is None or len(carry[0]) < count:
            pos = 80000 * index - 8000
            source.seek(max(0, pos) * 4)
            x = np.zeros(160000, dtype="<f4")
            source.readinto(x[max(0, -pos):])
            x *= gain
            raw = run(x, offset / frames)
            arrays = []
            start = 0
            for i in range(7):
                width = 88 if i < 4 else 1
                n = 1001 * width
                a = np.frombuffer(raw, "<f4", count=n, offset=4 * start).reshape(1001, width)
                if not np.isfinite(a).all():
                    raise ValueError("模型输出异常。")
                arrays.append(a[250 if index else 0:750])
                start += n
            carry = arrays if carry is None else [np.concatenate(pair) for pair in zip(carry, arrays)]
            index += 1
        yield [x[:count] for x in carry]
        carry = [x[count:] for x in carry]
        offset += count


def recognize(path, destination, peak, run):
    samples = Path(path).stat().st_size // 4
    if not 0 < samples <= 1800 * 16000 or not math.isfinite(peak) or peak < 1e-5:
        raise ValueError("请使用有声音且不超过 30 分钟的钢琴视频。")
    frames = math.ceil(samples / 160) + 100
    duration = samples / 16000
    post = RegressionPostProcessor(100, 88, 0.19, 0.3, 0.1, 0.2)
    with open(path, "rb") as source:
        stream = windows(source, min(12.0, 0.9 / peak), frames, run)
        notes, pedals = collect([(stream, 1)], KEYS, post, frames, duration, lambda *_: None)
    if not notes:
        raise ValueError("没有识别到钢琴音符。请确认视频第一条音轨包含清晰的钢琴独奏。")
    if len(notes) > 20000:
        raise ValueError("识别结果超过两万个音符，请先剪短视频。")
    write_transcription(Path(destination), duration, notes, pedals, lambda *_: None, pcm_samples=samples)
