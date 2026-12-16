# PianoFlow · 玻璃琴手

[作者主页：PromptHub · AI 提示词库与创作工具](https://prompthub.xin/)

> **源码公开 · 仅限个人非商业使用**　[许可全文](LICENSE) · [第三方声明](THIRD_PARTY.md)
>
> Source available for personal, non-commercial use only. No commercial use without separate written permission.

**[下载 macOS 安装包 · v4.2.0（Apple Silicon）](https://github.com/loiasdi/PianoFlow/releases/download/v4.2.0/PianoFlow-4.2.0-macOS-arm64.dmg)**　·　[所有版本与校验文件](https://github.com/loiasdi/PianoFlow/releases)

需要 macOS 15 或更高版本。打开 DMG，将「PianoFlow 4」拖到「应用程序」。发布版内置转录模型和运行环境，无需另装 Python 或 FFmpeg。应用采用本地签名，未经 Apple 公证；首次打开时 macOS 可能提示无法验证开发者。下方的源码构建步骤只面向开发者。

**把一段钢琴 MIDI 变成跟着音乐演奏的 3D 视频。** 在 Apple 芯片 Mac 上本地渲染，琴键、玻璃手、五线谱和灯光共用同一条演奏时间线。

A local-first piano visualizer for Apple Silicon Macs. Turn MIDI into a video with animated hands, synchronized notation and piano audio. Audio-to-MIDI transcription is optional; no model is needed for MIDI input.

![PianoFlow 键盘、玻璃琴手与同步五线谱](stage.jpg)

- **演奏**：优先保留双轨分手，也可重新分手或指定分界键。结合音阶、琶音、和弦、长音与前后乐句估算指法。
- **画面**：横屏、竖屏、方形，六种配色，可开关琴手、光效与谱面。支持片头、片尾和署名。
- **声音**：用钢琴采样重奏、保留输入录音或静音；可另存分手后的 MIDI。
- **离线处理**：音频转录模型需自行准备，应用不会上传录音。自动转录、指法和谱面不是人工校订的教学谱。

## 从源码运行 · Quick start

测试环境：Apple Silicon、macOS 15 或更新版本、Xcode Command Line Tools、原生 arm64 Python 3.10（测试用 3.10.14）。终端在仓库根目录执行；若你的命令名为 `python3.10`，用它替换第一行的 `python3`。

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r engine/requirements.txt
bash build.sh --dev
open 'build/PianoFlow 4.app'
```

选「示例曲 → 星汐」，按 `⌘R` 试听预览。也可以直接拖进 `.mid` 或 `.midi` 文件。详见[使用说明](使用说明.txt)。

**开发版不需要 DMG。** 它使用本仓库的 `.venv` 和 imageio-ffmpeg 提供的 FFmpeg，不能把 `.app` 单独移走。修改源码后退出应用，重新执行构建命令。初次安装依赖需要联网。

### 用命令行验证

```bash
(cd engine && ../.venv/bin/python -m unittest -v test_engine)
E="$PWD/build/PianoFlow 4.app/Contents/Resources/engine/launch.sh"
"$E" "$PWD/示例/星汐.mid" --inspect
"$E" "$PWD/示例/星汐.mid" --preview -o "$PWD/build/preview.mp4"
"$E" "$PWD/示例/星汐.mid" --ratio 1 --quality 1 -o "$PWD/build/portrait.mp4"
```

输入和输出请传绝对路径。`--ratio` 的 0 / 1 / 2 分别为横屏、竖屏、方形；`--quality` 的 0 / 1 / 2 分别为快速、高清、超清。`--preview` 只生成前 12 秒，使用快速画质。更多选项见 `"$E" --help`。

## 可选：音频转 MIDI

仓库不包含模型权重。**仅使用 MIDI 时请跳过本节。** 如已有兼容下述导出格式的 `piano.onnx`，设置 `PIANOFLOW_MODEL` 后重新构建即可：

```bash
PIANOFLOW_MODEL="/absolute/path/to/piano.onnx" bash build.sh --dev
```

如需自行转换，请先阅读[原模型的说明及许可](https://zenodo.org/records/4034264)，下载 `CRNN_note_F1=0.9677_pedal_F1=0.9186.pth`。转换脚本检查原始文件的 SHA-256，并比较 PyTorch 和 ONNX 推理结果。仅使用可信来源的权重。建议单独创建转换环境：

```bash
python3 -m venv .venv-convert
.venv-convert/bin/python -m pip install torch==2.12.1 onnx==1.17.0 protobuf==5.29.5 onnxruntime==1.21.0 mido==1.3.3 numpy==2.2.6
.venv-convert/bin/python model_src/convert.py '/absolute/path/to/CRNN_note_F1=0.9677_pedal_F1=0.9186.pth' "$PWD/piano.onnx"
PIANOFLOW_MODEL="$PWD/piano.onnx" bash build.sh --dev
```

重新打开应用后可导入 WAV、MP3、M4A 或 FLAC。优先使用清晰的钢琴独奏录音。未指定模型重新构建开发版时，会移除开发应用中的权重副本，不影响原文件。

## 项目结构

| 入口 | 用途 |
| --- | --- |
| `PianoFlow.swift` | SwiftUI 桌面应用、导入、预览与导出 |
| `engine/song.py`、`voices.py` | MIDI 时间线、分轨与左右手分配 |
| `engine/fingering.py`、`motion.py`、`anatomy.py` | 指法路径、落键、手部姿态与网格 |
| `engine/score.py` | 乐谱排版和音符位置映射 |
| `engine/piano.metal`、`render.mm` | Metal 渲染与视觉特效 |
| `engine/transcribe.py`、`model_src/` | 可选的音频转录与模型转换 |
| `engine/sound.py`、`encode.py` | 钢琴采样、混音与编码 |

`runtime.py` 和不带 `--dev` 的 `build.sh` 是维护者的独立应用打包工具，依赖已准备好的 `../pack/runtime`、`../pack/piano.onnx` 等外部资源，不是首次运行的入口。Git 源码树不含安装包或预组装的 Python 运行时，独立安装包见 Releases。

## 参与和许可

欢迎提交 Issue 或 Pull Request。反馈演奏问题时，请附最小可复现 MIDI、出现时间、预期指法和实际指法。请勿提交未获授权的乐曲、私人录音或模型文件。

PianoFlow 原创部分采用 [PianoFlow 个人非商业使用许可 1.0](LICENSE)，不是 MIT 或其他允许商业使用的开源许可。

- **允许**：个人学习、自用、修改、按许可在 GitHub 上 Fork 和贡献源码，以及分享无收益的个人作品。
- **未经另行书面授权不允许**：销售、商用集成、收费代做、付费课程、商业广告、制作有收益分成的视频、分发安装包或提供在线服务。
- 手部模型、钢琴采样、转录组件及其他依赖保留各自许可，见 [第三方声明](THIRD_PARTY.md)。
