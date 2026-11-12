#!/usr/bin/env bash
# Release build -> ./glancenews-release (optimised, stripped).
set -euo pipefail
cd "$(dirname "$0")/.."
export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"
NIMQT_DIR=$(nimble path nimqt)
nim cpp -d:release --hints:off --path:"$NIMQT_DIR" --nimcache:"${NIMCACHE:-$HOME/.cache/nim/glancenews_wayland_r}" --opt:speed --stackTrace:off --lineTrace:off --passL:-s -o:glancenews-release src/glancenews.nim
