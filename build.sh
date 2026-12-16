#!/bin/bash
# --dev uses this checkout's virtual environment. No distribution image needed.
set -euo pipefail
cd "$(dirname "$0")"
if [[ ${1:-} == --dev ]]; then
  app="$PWD/build/PianoFlow 4.app"
  py="$PWD/.venv/bin/python"
  [[ -x "$py" ]] || { echo 'Create .venv and install engine/requirements.txt first.' >&2; exit 1; }
  ffmpeg=$("$py" -c 'import imageio_ffmpeg; print(imageio_ffmpeg.get_ffmpeg_exe())')
  [[ -x "$ffmpeg" ]] || { echo 'FFmpeg executable not found.' >&2; exit 1; }
  mkdir -p build/bin
  ln -sf "$ffmpeg" build/bin/ffmpeg
  model=${PIANOFLOW_MODEL:-}
else
  app="${1:-$PWD/../pack/distribution/PianoFlow 4.app}"
  model=../pack/piano.onnx
  [[ -d ../pack/runtime ]] || { echo 'Missing ../pack/runtime. Use bash build.sh --dev for a source checkout.' >&2; exit 1; }
fi
if [[ -n "$model" && ! -f "$model" ]]; then echo 'Missing ONNX model.' >&2; exit 1; fi
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res/engine"
cp Info.plist "$app/Contents/"
cp PianoFlow.icns stage.jpg 使用说明.txt LICENSE THIRD_PARTY.md "$res/"
mkdir -p "$res/示例"
cp 示例/{余晖,星汐,琉璃花园}.mid "$res/示例/"
rsync -a --exclude __pycache__ --exclude .venv --exclude '*.dylib' --exclude '*.onnx*' --exclude runtime --exclude test_engine.py engine/ "$res/engine/"
if [[ ${1:-} == --dev ]]; then
  cat > "$res/engine/launch.sh" <<'LAUNCH'
#!/bin/bash
set -eu
cd "$(dirname "$0")"
root=$(cd ../../../../.. && pwd)
unset PYTHONHOME PYTHONPATH __PYVENV_LAUNCHER__
export PATH="$root/build/bin:/usr/bin:/bin" PYTHONUTF8=1 PYTHONNOUSERSITE=1
exec "$root/.venv/bin/python" -B -u main.py "$@"
LAUNCH
  chmod +x "$res/engine/launch.sh"
  if [[ -z "$model" ]]; then
    rm -f "$res/engine/piano.onnx"
    echo 'MIDI build: audio transcription requires PIANOFLOW_MODEL.'
  fi
else
  rsync -a ../pack/runtime/ "$res/engine/runtime/"
fi
if [[ -n "$model" ]]; then rsync -a "$model" "$res/engine/piano.onnx"; fi
clang++ -O3 -dynamiclib -Wl,-install_name,@rpath/lib.dylib -fobjc-arc -framework Foundation -framework Metal engine/render.mm -o "$res/engine/lib.dylib"
swiftc -parse-as-library -O PianoFlow.swift -o "$app/Contents/MacOS/PianoFlow"
codesign --force --sign - "$res/engine/lib.dylib"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
du -sh "$app"
