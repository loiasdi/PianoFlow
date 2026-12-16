# Third-party notices / 第三方组件

The project license covers original PianoFlow work only. Keep the following notices with the relevant files; they are not relicensed by this repository.

| Component | Source & terms | How it is used |
| --- | --- | --- |
| `engine/rig/right.glb` | [WebXR Input Profiles · generic-hand](https://github.com/immersive-web/webxr-input-profiles/tree/main/packages/assets/profiles/generic-hand), © 2019 Amazon, [MIT](engine/rig/LICENSE) | Hand mesh; mirrored, extended, subdivided and posed at runtime. Asset documentation: [upstream README](engine/rig/README.md). |
| `engine/samples/*.mp3` | [Salamander Grand Piano](https://github.com/Tonejs/audio/tree/master/salamander) by Alexander Holm via Tonejs/audio, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/), [original credits](engine/samples/README) | Selection of 16 piano samples. Playback trims, pitch-shifts, mixes and adds reverb. Retain attribution when publishing a sampled performance. |
| `engine/decoder/`, `model_src/piano_transcription_inference/` | Qiuqiang Kong, [piano-transcription-inference](https://github.com/qiuqiangkong/piano_transcription_inference), [MIT notice](engine/decoder/NOTICE.txt) | Adapted decoder and model conversion sources. |
| Transcription weights | [Zenodo record 4034264](https://zenodo.org/records/4034264) | **Not included.** Review the original terms before obtaining or redistributing any original or converted weights. |

The Python interpreter, its installed dependencies, FFmpeg and the ONNX runtime binaries are **not** distributed in the Git repository. See [requirements](engine/requirements.txt) for pinned direct Python dependencies. These include Verovio, resvg-py, mido, NumPy, SciPy, Pillow, ONNX Runtime and imageio-ffmpeg. Rendering launches FFmpeg as a separate process and uses libx264. The licenses of these tools are separate from the PianoFlow license. The texts in `engine/licenses/` are supplementary, not a complete binary distribution compliance package.

发布用钢琴采样生成的作品时，请保留署名，例如：**Salamander Grand Piano — Alexander Holm, CC BY 3.0, via Tonejs/audio; selected, retuned, mixed and reverberated.** 请附上表中采样来源及许可链接。录音、乐谱和导入的 MIDI 由各自权利人保有权利。

本仓库仅发布源码及列明的素材。本项目的个人非商业许可不授予分发安装包的权利。若另获书面授权分发打包应用，还需检查随附组件、模型和媒体的许可、署名、对应源码等要求；本机签名并非 Apple 发行签名或公证。
