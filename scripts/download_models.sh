#!/usr/bin/env bash
# Downloads every model GuitarTabTranscriber needs, pinned to exact revisions
# and verified by SHA-256, so the app can run fully offline afterwards.
#
#   scripts/download_models.sh [target-dir]
#
# Default target: ~/Library/Application Support/GuitarTabTranscriber/Models
#
# Models:
#   htdemucs_6s   HT-Demucs 6-stem source separation, MLX safetensors (MIT)
#                 https://huggingface.co/iky1e/demucs-mlx (converted from facebookresearch/demucs)
#   basic-pitch   Spotify Basic Pitch ICASSP-2022 Core ML model (Apache-2.0)
#                 https://github.com/spotify/basic-pitch
set -euo pipefail

TARGET="${1:-$HOME/Library/Application Support/GuitarTabTranscriber/Models}"

DEMUCS_REPO="iky1e/demucs-mlx"
DEMUCS_REV="3ff2e582c1456c6a03a077b6e47254e0ba41bdcf"
DEMUCS_MODEL="htdemucs_6s"
DEMUCS_SHA256="d298f7f746bf53c21baad44fb08e88807ef47feb551dd22f1601a546c85b8e02"

BASIC_PITCH_REV="fa5997af0a8210982619003269994a1be25eddf3"
BASIC_PITCH_BASE="https://raw.githubusercontent.com/spotify/basic-pitch/${BASIC_PITCH_REV}/basic_pitch/saved_models/icassp_2022/nmp.mlpackage"
BASIC_PITCH_FILES=(
  "Manifest.json"
  "Data/com.apple.CoreML/model.mlmodel"
  "Data/com.apple.CoreML/weights/weight.bin"
)

fetch() { # url dest
  local url="$1" dest="$2"
  mkdir -p "$(dirname "$dest")"
  if [[ -s "$dest" ]]; then echo "  = $(basename "$dest") (already present)"; return; fi
  echo "  ↓ $url"
  curl -fL --retry 4 --retry-delay 2 --progress-bar -o "$dest.part" "$url"
  mv "$dest.part" "$dest"
}

verify_sha() { # file sha
  local actual
  actual="$(shasum -a 256 "$1" | awk '{print $1}')"
  if [[ "$actual" != "$2" ]]; then
    echo "error: checksum mismatch for $1" >&2
    echo "  expected $2" >&2
    echo "  actual   $actual" >&2
    rm -f "$1"
    exit 1
  fi
}

echo "Models directory: $TARGET"
mkdir -p "$TARGET"

echo "[1/2] Demucs ${DEMUCS_MODEL} (MLX, ~110 MB)"
DEMUCS_DIR="$TARGET/$DEMUCS_MODEL"
HF="https://huggingface.co/${DEMUCS_REPO}/resolve/${DEMUCS_REV}"
fetch "$HF/${DEMUCS_MODEL}.safetensors" "$DEMUCS_DIR/${DEMUCS_MODEL}.safetensors"
fetch "$HF/${DEMUCS_MODEL}_config.json" "$DEMUCS_DIR/${DEMUCS_MODEL}_config.json"
verify_sha "$DEMUCS_DIR/${DEMUCS_MODEL}.safetensors" "$DEMUCS_SHA256"

echo "[2/2] Basic Pitch (Core ML, ~0.3 MB)"
BP_DIR="$TARGET/basic-pitch"
for f in "${BASIC_PITCH_FILES[@]}"; do
  fetch "$BASIC_PITCH_BASE/$f" "$BP_DIR/nmp.mlpackage/$f"
done
if xcrun --find coremlcompiler >/dev/null 2>&1; then
  rm -rf "$BP_DIR/nmp.mlmodelc"
  xcrun coremlcompiler compile "$BP_DIR/nmp.mlpackage" "$BP_DIR" >/dev/null
  echo "  ✓ compiled nmp.mlmodelc"
else
  echo "  (coremlcompiler not found; the app compiles the model on first launch)"
fi

echo "Done."
du -sh "$DEMUCS_DIR" "$BP_DIR"
