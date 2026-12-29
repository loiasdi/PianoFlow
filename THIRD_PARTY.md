# Third-party notices / 第三方组件

The project license covers original PianoFlow work only. Keep the following notices with the relevant files; they are not relicensed by this repository.

| Component | Source & terms | How it is used |
| --- | --- | --- |
| `mobile/Fonts/Bravura.otf` | [Bravura](https://github.com/steinbergmedia/bravura), © 2026 Steinberg Media Technologies GmbH, [SIL OFL 1.1](mobile/Fonts/Bravura-LICENSE.txt) | Unmodified music font for the iOS score reader and video overlay. Bundled with its license in `Notices/`. |
| `engine/rig/right.glb` | [WebXR Input Profiles · generic-hand](https://github.com/immersive-web/webxr-input-profiles/tree/main/packages/assets/profiles/generic-hand), © 2019 Amazon, [MIT](engine/rig/LICENSE) | Hand mesh; mirrored, extended, subdivided and posed at runtime. Asset documentation: [upstream README](engine/rig/README.md). |
| `engine/samples/*.mp3` | [Salamander Grand Piano](https://github.com/Tonejs/audio/tree/master/salamander) by Alexander Holm via Tonejs/audio, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/), [original credits](engine/samples/README) | Selection of 16 piano samples. Playback trims, pitch-shifts, mixes and adds reverb. Retain attribution when publishing a sampled performance. |
| `engine/decoder/`, `model_src/piano_transcription_inference/` | Qiuqiang Kong, [piano-transcription-inference](https://github.com/qiuqiangkong/piano_transcription_inference), [MIT notice](engine/decoder/NOTICE.txt) | Adapted decoder and model conversion sources. |
| iOS · Microsoft ONNX Runtime 1.21.0 | Microsoft.ML.OnnxRuntime (NuGet), MIT | Statically linked on iOS. See Notices/ONNXRuntime.txt and Notices/ONNXThirdParty.txt in the app. |
| Transcription weights | [Zenodo record 4034264](https://zenodo.org/records/4034264) | The Git source tree excludes the weights. The macOS release and offline iOS build include an ONNX conversion (FP32, opset 17, no fine-tuning) of *High-resolution Piano Transcription with Pedals by Regressing Onsets and Offsets Times*, Qiuqiang Kong, [DOI 10.5281/zenodo.4034264](https://doi.org/10.5281/zenodo.4034264), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). |

The Python interpreter, its installed dependencies, FFmpeg and the ONNX runtime binaries are **not** distributed in the Git repository. See [requirements](engine/requirements.txt) for pinned direct Python dependencies. These include Verovio, resvg-py, mido, NumPy, SciPy, Pillow, ONNX Runtime and imageio-ffmpeg. Rendering launches FFmpeg as a separate process and uses libx264. The licenses of these tools are separate from the PianoFlow license. The texts in `engine/licenses/` are supplementary, not a complete binary distribution compliance package.

发布用钢琴采样生成的作品时，请保留署名，例如：**Salamander Grand Piano — Alexander Holm, CC BY 3.0, via Tonejs/audio; selected, retuned, mixed and reverberated.** 请附上表中采样来源及许可链接。录音、乐谱和导入的 MIDI 由各自权利人保有权利。

Git 源码树与独立安装包包含的组件不同。本项目的个人非商业许可不授予分发安装包的权利。若另获书面授权分发打包应用，还需检查随附组件、模型和媒体的许可、署名、对应源码等要求；本机签名并非 Apple 发行签名或公证。

## macOS arm64 DMG · v4.2.0

The app-specific restrictions in LICENSE do not restrict the following separately licensed components. The release includes a [companion source archive](https://github.com/loiasdi/PianoFlow/releases/download/v4.2.0/PianoFlow-4.2.0-ThirdParty-Sources.zip) with upstream sources and build information. The archive is not required to run the app.

- FFmpeg 7.1.6 (FFmpeg developers) with x264 (VideoLAN x264 developers, revision 31e19f92) runs as a separate executable, GPL v2 or later. See `engine/licenses/GPLv2.txt`. The release build is compiled from source, not the imageio-ffmpeg binary used in development.
- Verovio 6.4.1 (RISM Digital Center and contributors), LGPL v3, dynamically loaded. See its `dist-info/licenses` in the bundled Python runtime. GNU gettext 1.0 libintl, LGPL v2.1 or later; SciPy's GCC runtime libraries retain their upstream terms, including the GCC Runtime Library Exception where applicable and LGPL for libquadmath.
- Python 3.10.14 includes the PSF license under `engine/runtime/lib/python3.10/LICENSE.txt`. Runtime package notices are under `site-packages` and `engine/licenses`. The runtime is relocated, reduced and locally signed. The ONNX Runtime notices are inside `site-packages/onnxruntime`.
- Users may replace, modify and debug the separately licensed libraries for their own use under their respective terms, including reverse engineering for debugging such modifications. After replacing binaries locally, re-sign the modified app as needed. These notices do not imply endorsement by the upstream authors.
