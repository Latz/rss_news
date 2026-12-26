#!/usr/bin/env bash
# Release build -> ./feedmatrix-release (optimised, stripped).
#
# Input:  the sources; $QMAKE_PATH and $NIMCACHE if set.
# Output: ./feedmatrix-release
set -euo pipefail
cd "$(dirname "$0")/.."
export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"
NIMQT_DIR=$(nimble path nimqt)
nim cpp -d:release --opt:speed --stackTrace:off --lineTrace:off --hints:off --passL:-s --path:"$NIMQT_DIR" \
  --nimcache:"${NIMCACHE:-$HOME/.cache/nim/feedmatrix_wayland_r}" -o:feedmatrix-release src/feedmatrix.nim
