#!/usr/bin/env bash
#
# Download a transcribe.cpp GGUF model from Hugging Face into the location the
# app and CLI look for it:
#
#   ~/Library/Application Support/TranscribeMac/Models/<id>-<QUANT>.gguf
#
# Usage:
#   scripts/download-model.sh [MODEL_ID] [QUANT]
#
#   MODEL_ID  default: parakeet-unified-en-0.6b
#   QUANT     default: Q5_K_M   (one of F32 F16 Q8_0 Q6_K Q5_K_M Q4_K_M)
#
# Examples:
#   scripts/download-model.sh                                   # recommended default
#   scripts/download-model.sh whisper-small Q8_0
#   scripts/download-model.sh nemotron-3.5-asr-streaming-0.6b Q5_K_M
#
# All models are hosted under https://huggingface.co/handy-computer and are the
# canonical, WER-validated ports referenced by transcribe.cpp.

set -euo pipefail

MODEL_ID="${1:-parakeet-unified-en-0.6b}"
QUANT="${2:-Q5_K_M}"
ORG="handy-computer"

# Known models (mirrors Sources/TranscribeCore/ModelCatalog.swift).
case "$MODEL_ID" in
  parakeet-unified-en-0.6b|parakeet-tdt-0.6b-v2|nemotron-3.5-asr-streaming-0.6b|whisper-small) ;;
  *) echo "warning: '$MODEL_ID' is not in the curated list; trying anyway." >&2 ;;
esac

case "$QUANT" in
  F32|F16|Q8_0|Q6_K|Q5_K_M|Q4_K_M) ;;
  *) echo "error: QUANT must be one of F32 F16 Q8_0 Q6_K Q5_K_M Q4_K_M" >&2; exit 1 ;;
esac

FILE="${MODEL_ID}-${QUANT}.gguf"
URL="https://huggingface.co/${ORG}/${MODEL_ID}-gguf/resolve/main/${FILE}?download=true"
DEST_DIR="${HOME}/Library/Application Support/TranscribeMac/Models"
DEST="${DEST_DIR}/${FILE}"

mkdir -p "$DEST_DIR"

if [[ -f "$DEST" ]]; then
  echo "Already present: $DEST"
  exit 0
fi

echo "Downloading $FILE"
echo "  from $URL"
echo "  to   $DEST"

# -L follow redirects (HF -> CDN), -C - resume a partial download, --fail on 4xx/5xx.
curl -L --fail -C - -o "$DEST" "$URL"

echo "Done: $DEST"
echo
echo "The app (Settings ▸ Model) and the CLI will now find it:"
echo "  swift run transcribe-cli samples/tone-16k-mono.wav --model \"$DEST\""
