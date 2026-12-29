"""One active MIDI project per interpreter. Called only on the Python worker."""
from bisect import bisect_right
from io import BytesIO
import json
from pathlib import Path
import sys

import numpy as np
from motion import Motion, frame_index
from scene import parameters
from song import read
from .notation import layout


def preflight(path):
    """Validate the SMF and return only its header and declared track chunks."""
    with path.open("rb") as source:
        data = source.read(12_000_001)
    if len(data) > 12_000_000:
        raise ValueError("MIDI 超过 12 MB，请先拆分。")
    if len(data) < 14 or data[:4] != b"MThd":
        raise ValueError("请选择标准 MIDI 文件。")
    pos = 8 + int.from_bytes(data[4:8], "big")
    tracks = int.from_bytes(data[10:12], "big")
    if not 14 <= pos <= len(data) or not 1 <= tracks <= 256:
        raise ValueError("不支持的 MIDI 文件头或轨道数量。")

    def read_byte():
        nonlocal pos
        if pos >= end:
            raise ValueError("MIDI 事件越过轨道边界。")
        pos += 1
        return data[pos - 1]

    def variable():
        n = 0
        for _ in range(4):
            byte = read_byte()
            n = (n << 7) | (byte & 127)
            if byte < 128:
                return n
        raise ValueError("MIDI 事件长度无效。")

    count = 0
    view = memoryview(data)
    chunks = [view[:pos]]
    while tracks:
        if pos + 8 > len(data):
            raise ValueError("无法读取 MIDI 轨道。")
        end = pos + 8 + int.from_bytes(data[pos+4:pos+8], "big")
        if end > len(data):
            raise ValueError("MIDI 数据块不完整。")
        if data[pos:pos+4] != b"MTrk":
            # Mido 1.3.3 expects consecutive MTrk chunks. Skip exactly the
            # declared payload, even if it contains the bytes 'MTrk'.
            pos = end
            continue
        chunks.append(view[pos:end])
        tracks -= 1
        pos += 8
        status = 0
        while pos < end:
            count += 1
            if count > 100_000:
                raise ValueError("MIDI 消息过多，请先拆分。")
            variable()
            kind = read_byte()
            if kind >= 128:
                if kind < 240:
                    status = kind
                elif kind != 255:
                    status = 0
            else:
                kind = status
                pos -= 1  # Running status: the byte belongs to the payload.
            if kind in (240, 247, 255):
                if kind == 255:
                    read_byte()
                length = variable()
                if length > 65536:
                    raise ValueError("MIDI 附加数据过大。")
                pos += length
            elif 128 <= kind <= 239:
                pos += 1 if 192 <= kind <= 223 else 2
            else:
                raise ValueError("MIDI 事件格式无效。")
        if pos != end:
            raise ValueError("MIDI 事件越过轨道边界。")
    if sum(map(len, chunks)) == len(data):
        return BytesIO(data)
    return BytesIO(b"".join(chunks))


FULL_LENGTH = 1800.01  # Matches the shared song.read duration guard.


class Project:
    def __init__(self, path, split, fps, start=0.0, track=-1, length=FULL_LENGTH):
        path = Path(path)
        if not 0 < length <= FULL_LENGTH or fps not in (30, 60) or not -1 <= split <= 108 or track < -1:
            raise ValueError("无效的演奏选项。")
        with preflight(path) as stream:
            song = read(stream, split=split, track=track, synced=None,
                        max_events=20000, max_bars=1000)
        if not 0 <= start < song.duration:
            raise ValueError("开始时间超出曲长。")
        self.start, self.fps = start, fps
        duration = min(length, song.duration - start)
        self.frames = max(1, frame_index(duration, fps))
        self.page_frames = [frame_index(at - start, fps) for at in song.pages]
        self.motion = Motion(song, fps=fps, origin=start, clip_frames=self.frames)
        attack = next((e["at"] for e in song.events if e["at"] >= start), start)
        poster = frame_index(attack - start, fps)
        try:
            pages = layout(song)
            for page, frame in zip(pages, self.page_frames):
                page["turnFrame"] = frame
        except (ValueError, KeyError, ArithmeticError, IndexError):
            pages = []
            song.summary["warnings"].append("此曲暂时无法排谱，仍可生成无谱视频。")
        self.summary = dict(
            song.summary, systems=pages, frames=self.frames, fps=fps, start=start,
            clipEnd=min(song.duration, start + duration),
            posterFrame=poster if poster < self.frames else 0,
            tracks=[dict(tr, name=tr["name"][:128]) for tr in song.summary["tracks"]],
            python=sys.version.split()[0], numpy=np.__version__,
            notes=[dict(pitch=e["pitch"], hand=e["hand"], velocity=e["velocity"],
                        finger=e["finger"] + 1 if "finger" in e else None,
                        tick=e["tick"], at=e["at"], sound=e["sound"])
                   for e in song.events],
        )

    def sample(self, k, width, height, style, show_score=False):
        import anatomy
        if not (0 <= k < self.frames and 0 <= style < 6 and
                1 <= width <= 1920 and 1 <= height <= 1920):
            raise ValueError("无效的预览帧。")
        t = self.start + k / self.fps
        page = max(0, bisect_right(self.page_frames, k) - 1)
        par = parameters(self.motion, t, width, height, page, self.fps,
                         int(height > width), style, True, bool(show_score and self.summary['systems']), False)
        # Keep poses on the full performance clock, but show clip progress.
        par[4, 3] = k / max(1, self.frames - 1)
        mesh = anatomy.animate(par, t)
        for a, shape in ((par, (2048, 4)), (mesh, (40018, 8))):
            if (a.shape != shape or a.dtype != np.float32 or
                    not a.flags.c_contiguous or not np.isfinite(a).all()):
                raise ValueError("手部帧数据异常。")
        return par, mesh


_active = None


def plan(path, split, fps, start, track, length=FULL_LENGTH):
    global _active
    project = Project(path, split, fps, start, track, length)
    def encode():
        return json.dumps(project.summary, allow_nan=False, ensure_ascii=False,
                          separators=(",", ":")).encode()
    data = encode()
    if len(data) > 8 * 1024 * 1024 and project.summary["systems"]:
        project.summary["systems"] = []
        project.summary["warnings"].append("谱面过大，已关闭乐谱显示。")
        data = encode()
    if len(data) > 8 * 1024 * 1024:
        raise ValueError("演奏方案过大，请先拆分 MIDI。")
    _active = project
    return data


def sample(frame, width, height, style, show_score=False):
    if _active is None:
        raise ValueError("尚未导入 MIDI。")
    return _active.sample(frame, width, height, style, show_score)
