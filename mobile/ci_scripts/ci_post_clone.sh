#!/bin/bash
set -euo pipefail

# Xcode Cloud runs this script immediately after cloning the repository.
# It prepares the offline Python 3.14 runtime, NumPy/Mido wheels, ONNX Runtime,
# the piano transcription model, and baked hand mesh data required by embed.sh.

REPO_ROOT="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$REPO_ROOT"

echo "[ci_post_clone] Repository root: $REPO_ROOT"

# 1. Ensure the offline piano model (piano.onnx) is available for model.py.
MODEL_TARGET="$REPO_ROOT/build/ios/ort/piano.onnx"
if [[ ! -f "$MODEL_TARGET" && ! -f "$REPO_ROOT/engine/piano.onnx" ]]; then
  if [[ -n "${PIANOFLOW_MODEL_URL:-}" ]]; then
    echo "[ci_post_clone] Downloading piano.onnx from PIANOFLOW_MODEL_URL..."
    mkdir -p "$(dirname "$MODEL_TARGET")"
    curl --fail --location --proto '=https' --retry 3 --max-time 600 \
      "$PIANOFLOW_MODEL_URL" -o "${MODEL_TARGET}.pending"
    mv "${MODEL_TARGET}.pending" "$MODEL_TARGET"
  else
    echo "error: piano.onnx not found. Set PIANOFLOW_MODEL_URL in Xcode Cloud environment variables or commit engine/piano.onnx via Git LFS." >&2
    exit 1
  fi
fi

# 2. Create an isolated Python venv with numpy + scipy for mobile/Tools/prepare.py.
VENV_DIR="${TMPDIR:-/tmp}/pianoflow-ci-venv"
python3 -m venv "$VENV_DIR"
"$VENV_DIR/bin/python" -m pip install --upgrade --quiet pip
"$VENV_DIR/bin/python" -m pip install --quiet numpy scipy

# 3. Fetch pinned iOS dependencies (CPython 3.14, NumPy, ORT) and bake hand rig.
export PIANOFLOW_MODEL="$MODEL_TARGET"
"$VENV_DIR/bin/python" "$REPO_ROOT/mobile/Tools/prepare.py"

echo "[ci_post_clone] iOS build dependencies ready."
