import argparse, json, sys, os, signal, math, tempfile
from pathlib import Path
from bisect import bisect_right
from song import read

ROOT = Path(__file__).resolve().parent


def update(progress, text):
    print(f"{progress:.4f}|{text}", flush=True)


def cancel(*args):
    raise KeyboardInterrupt


from encode import encoder
from PIL import Image
from song import X


def render(song, dest, opt):
    import numpy as np, ctypes as ct, anatomy
    from motion import Motion
    from sound import audio
    from score import Score

    quality = 0 if opt.preview else opt.quality
    large, small, fps = [(1280, 720, 30), (1920, 1080, 60), (3840, 2160, 30)][quality]
    outw, outh = [(large, small), (small, large), (small, small)][opt.ratio]
    W, H = (
        [(3200, 1800), (1440, 2560), (1600, 1600)][opt.ratio]
        if quality == 1
        else (outw, outh)
    )
    anchor = [0.448, 0.598, 0.524][opt.ratio]
    horizon = (
        [0, 0.188, 0.154][opt.ratio]
        if opt.title or opt.artist
        else [0, 0.074, 0.06][opt.ratio]
    )
    total = math.ceil(fps * song.duration)
    update(0.025, "安排左右手与指法")
    motion = Motion(song)
    score = None if opt.no_score else Score(song)
    for w in song.summary["warnings"]:
        print("warn|" + w, flush=True)
    with tempfile.TemporaryDirectory(prefix="pianoflow-") as cache:
        wav = None
        if opt.audio == "piano":
            wav = Path(cache) / "piano.wav"
            update(0.045, "合成钢琴与踏板延音")
            audio(song, song.duration, wav)
        elif opt.audio == "original":
            wav = opt.original
            if not wav or not wav.is_file():
                raise ValueError("找不到原始音频，请重新导入。")
            update(0.045, "同步原声与琴键")
        update(0.095, "准备谱面与玻璃琴手")
        lib = ct.CDLL(str(ROOT / "lib.dylib"))
        lib.frame.argtypes = [ct.c_int] * 2 + [ct.c_void_p] * 4
        lib.setup.argtypes = [ct.c_int] * 4 + [ct.c_void_p]
        nverts = anatomy.M.shape[0] * 2
        if lib.setup(W, H, nverts, anatomy.indices.size, anatomy.indices.ctypes.data):
            raise RuntimeError("无法启动 Metal 渲染器。")
        buf = np.empty((H, W, 4), np.uint8)
        layers = np.zeros((2, H, W), np.uint8)
        prev = -1
        tw, th, x, y = (
            round(W * 0.918),
            round(H * 0.332),
            round(W * 0.041),
            round(H * 0.053),
        )
        with encoder(W, H, outw, outh, fps, wav, dest, opt, song.duration) as pipe:
            for k in range(total):
                t = k / fps
                p = max(0, bisect_right(song.pages, t) - 1)
                change = p != prev
                if change and score:
                    for j in (0, 1):
                        if j == 0 and p == prev + 1 and prev >= 0:
                            layers[0] = layers[1]
                            continue
                        if p + j >= len(song.pages):
                            layers[1] = layers[0]
                            continue
                        src = score.page(p + j)
                        layers[j, y : y + th, x : x + tw] = np.asarray(
                            Image.fromarray(src).resize(
                                (tw, th), Image.Resampling.LANCZOS
                            )
                        )
                    prev = p
                prev = p
                par = motion.frame(t, W, H, p)
                par[3] = [anchor, opt.style, not opt.no_fx, not opt.no_score]
                par[4] = [
                    not opt.no_hands,
                    0,
                    horizon,
                    t / max(song.duration - 1 / fps, 0.005),
                ]
                if (opt.ratio or opt.no_score) and not opt.no_fx:
                    limit = 1.85
                    notes = song.events[
                        bisect_right(motion.ends, t) : bisect_right(
                            motion.times, t + limit
                        )
                    ]
                    for idx, e in enumerate(notes[:1024]):
                        par[1024 + idx] = [
                            X(e["pitch"]),
                            (e["at"] - t) / limit,
                            (max(e["at"] + 0.075, e["off"]) - t) / limit,
                            (2 * e["hand"] - 1) * (0.48 + e["velocity"] / 170),
                        ]
                    par[4, 1] = min(1024, len(notes))
                mesh = (
                    anatomy.animate(par, t)
                    if not opt.no_hands
                    else np.zeros((nverts, 8), "f")
                )
                if (
                    mesh.nbytes != nverts * 32
                    or par.nbytes != 32768
                    or not np.isfinite(mesh).all()
                ):
                    raise ValueError("手部模型数据异常。")
                if lib.frame(
                    W,
                    H,
                    par.ctypes.data,
                    buf.ctypes.data,
                    layers.ctypes.data if change else None,
                    mesh.ctypes.data,
                ):
                    raise RuntimeError(f"Metal 渲染失败，第 {k} 帧。")
                pipe.write(buf.data)
                if k % 12 == 0:
                    update(
                        0.1 + 0.89 * k / total,
                        f"渲染第 {p+1} / {len(song.pages)} 页 · {k+1} / {total} 帧",
                    )
            update(0.995, "封装音频与画面")
    update(1, "已完成")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("file", type=Path)
    ap.add_argument("--inspect", action="store_true")
    ap.add_argument("-o", "--output", type=Path)
    ap.add_argument("--split", type=int, default=0)
    ap.add_argument("--track", type=int, default=-1)
    ap.add_argument("--preview", action="store_true")
    ap.add_argument("--quality", type=int, choices=range(3), default=1)
    ap.add_argument("--ratio", type=int, choices=range(3), default=0)
    ap.add_argument("--style", type=int, choices=range(6), default=0)
    ap.add_argument("--sensitivity", type=int, choices=range(3), default=1)
    ap.add_argument("--audio", choices=("piano", "original", "silent"), default="piano")
    ap.add_argument("--original", type=Path)
    ap.add_argument("--transcribe", type=Path)
    ap.add_argument("--midi", type=Path)
    for k in ["mark", "artist", "title", "intro", "outro"]:
        ap.add_argument("--" + k, default="")
    for k in ["no-score", "no-hands", "no-fx", "fade"]:
        ap.add_argument("--" + k, action="store_true")
    a = ap.parse_args()
    src = a.file.resolve()
    os.chdir(ROOT)
    if not src.is_file():
        raise ValueError("找不到所选文件，请重新导入。")
    if a.transcribe:
        from transcribe import transcribe

        if a.transcribe.suffix.lower() != ".mid" or a.transcribe.resolve() == src:
            raise ValueError("无效的转录位置。")
        transcribe(src, a.transcribe, update, a.sensitivity)
        a.original = src
        src = a.transcribe
    song = read(src, a.split, a.track, synced=bool(a.original))
    if a.inspect:
        print(json.dumps(song.summary, ensure_ascii=False))
        return
    dest = a.midi or a.output
    if (
        not dest
        or dest.resolve() == src
        or (a.original and dest.resolve() == a.original.resolve())
    ):
        raise ValueError("请另选保存位置，不能覆盖源文件。")
    if a.midi:
        from transcribe import export_midi

        if dest.suffix.lower() not in (".mid", ".midi"):
            raise ValueError("请使用 .mid 扩展名。")
        export_midi(src, dest, song)
        update(1, "已导出双手 MIDI")
        return
    if dest.suffix.lower() != ".mp4":
        raise ValueError("请使用 .mp4 扩展名。")
    if a.preview:
        if song.duration > 12:
            a.outro = ""
        song.duration = min(12.0, song.duration)
    render(song, dest, a)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, cancel)
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception as ex:
        print("error|" + str(ex), file=sys.stderr, flush=True)
        sys.exit(1)
