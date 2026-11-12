#!/usr/bin/env bash
# Release build -> ./reader-release (optimised, stripped).
set -euo pipefail
cd "$(dirname "$0")/.."
export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"
NIMQT_DIR=$(nimble path nimqt)
nim cpp -d:release --opt:speed --stackTrace:off --lineTrace:off --hints:off --passL:-s --path:"$NIMQT_DIR" \
  --nimcache:"${NIMCACHE:-$HOME/.cache/nim/reader_wayland_r}" -o:reader-release src/reader.nim
