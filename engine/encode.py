import subprocess, tempfile, math
from contextlib import contextmanager
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont


def labels(path, w, h, opt, card=None):
    # Render user text directly into transparent pixels, never into ffmpeg filter expressions.
    im = Image.new("RGBA", (w, h))
    draw = ImageDraw.Draw(im)
    portrait = h > w
    light = opt.style == 4
    ink = (17, 29, 49, 255) if light else (247, 245, 255, 255)

    def text(s, xy, px, limit, anchor, fill=ink):
        s = s.replace("\n", " ").strip()[:100]
        if not s:
            return
        fontpath = "/System/Library/Fonts/STHeiti Medium.ttc"

        def font(n):
            return ImageFont.truetype(fontpath, max(10, int(n)))

        f = font(px)
        f = font(px * min(1, limit / max(1, draw.textlength(s, font=f))))
        draw.text(
            xy,
            s,
            font=f,
            anchor=anchor,
            fill=fill,
            stroke_width=0 if light else max(1, w // 1200),
            stroke_fill=(6, 8, 18, 168),
        )

    if card:
        draw.rectangle((0, 0, w, h), fill=(5, 7, 20, 182))
        text(
            card,
            (w * 0.50, h * 0.48),
            min(w, h) * 0.071,
            w * 0.82,
            "mm",
            (253, 243, 222, 255),
        )
        draw.line(
            [(w * 0.458, h * 0.56), (w * 0.542, h * 0.56)],
            fill=(237, 195, 137, 230),
            width=max(1, w // 680),
        )
        im.save(path)
        return
    if h >= w:
        title_y = 0.099 if portrait else 0.073
        text(
            opt.title,
            (w * 0.50, h * title_y),
            w * (0.061 if portrait else 0.047),
            w * 0.83,
            "mm",
        )
        text(
            opt.artist,
            (w * 0.50, h * (title_y + (0.045 if portrait else 0.049))),
            w * (0.029 if portrait else 0.024),
            w * 0.74,
            "mm",
            ink[:3] + (191,),
        )
    else:
        caption = "   /   ".join(x for x in [opt.title, opt.artist] if x)
        if caption:
            draw.rectangle((0, h * 0.933, w, h), fill=(5, 8, 24, 145))
            text(
                caption,
                (w * 0.028, h * 0.966),
                w * 0.0156,
                w * 0.62,
                "lm",
                (244, 244, 255, 245),
            )
    text(
        opt.mark,
        (w * 0.97, h * (0.965 if h < w else 0.903)),
        w * (0.014 if h < w else 0.023),
        w * 0.29,
        "rm",
        (235, 236, 255, 196),
    )
    im.save(path)


@contextmanager
def encoder(W, H, outw, outh, fps, wav, output, opt, duration):
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".pianoflow-") as tmp:
        staged = Path(tmp) / "film.mp4"
        label = Path(tmp) / "type.png"
        cmd = [
            "ffmpeg",
            "-nostdin",
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgba",
            "-s",
            f"{W}x{H}",
            "-framerate",
            str(fps),
            "-i",
            "-",
        ]
        if wav:
            cmd += ["-protocol_whitelist", "file,pipe", "-i", str(wav)]
        f = f"[0:v]scale={outw}:{outh}:flags=lanczos:out_color_matrix=bt709,setsar=1,format=yuv420p"
        if opt.title or opt.mark or opt.artist:
            labels(label, outw, outh, opt)
            cmd += ["-i", str(label)]
            index = 2 if wav else 1
            f += f"[scene];[scene][{index}:v]overlay=0:0:repeatlast=1:format=yuv420"
        index = (2 if wav else 1) + int(bool(opt.title or opt.mark or opt.artist))
        span = min(2.2, duration * 0.38)
        ramp = min(0.38, span * 0.27)
        for n, caption in enumerate((opt.intro, opt.outro)):
            if not caption.strip() or span < 0.18:
                continue
            png = Path(tmp) / f"card{n}.png"
            labels(png, outw, outh, opt, caption)
            cmd += [
                "-loop",
                "1",
                "-framerate",
                str(fps),
                "-t",
                str(span),
                "-i",
                str(png),
            ]
            start = (duration - span) * n
            f += f"[base{n}];[{index}:v]format=rgba,fade=t=in:st=0:d={ramp}:alpha=1,fade=t=out:st={span-ramp}:d={ramp}:alpha=1,setpts=PTS+{start}/TB[c{n}];[base{n}][c{n}]overlay=eof_action=pass:repeatlast=0"
            index += 1
        if opt.fade:
            fade = min(0.65, duration * 0.28)
            f += f",fade=in:d={fade:.4f},fade=out:st={duration-fade:.4f}:d={fade:.4f}"
        cmd += [
            "-filter_complex_threads",
            "3",
            "-filter_complex",
            f + "[v]",
            "-map",
            "[v]",
        ]
        if wav:
            cmd += [
                "-map",
                "1:a:0",
                "-af",
                f"atrim=duration={duration:.7f},asetpts=PTS-STARTPTS",
                "-c:a",
                "aac",
                "-b:a",
                "320k",
                "-ac",
                "2",
            ]
        else:
            cmd += ["-an"]
        cmd += [
            "-c:v",
            "libx264",
            "-threads",
            "5",
            "-crf",
            "16" if fps == 60 else "18",
            "-preset",
            "veryfast",
            "-pix_fmt",
            "yuv420p",
            "-colorspace",
            "bt709",
            "-color_primaries",
            "bt709",
            "-color_trc",
            "bt709",
            "-metadata",
            f"title={opt.title or (opt.original or opt.file).stem} | PianoFlow 4",
            "-metadata",
            f"artist={opt.artist}",
            "-movflags",
            "+faststart",
        ]
        if opt.audio == "piano":
            cmd += [
                "-metadata",
                "comment=Piano samples: Salamander Grand Piano by Alexander Holm, CC BY 3.0; via Tonejs/audio; retuned and mixed.",
            ]
        with subprocess.Popen(cmd + [str(staged)], stdin=subprocess.PIPE) as ff:
            try:
                yield ff.stdin
                ff.stdin.close()
                if ff.wait():
                    raise ValueError("视频编码失败，请检查音频及可用磁盘空间。")
            except BaseException:
                if ff.poll() is None:
                    ff.kill()
                raise
        staged.replace(output)
