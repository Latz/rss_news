#!/usr/bin/env bash
# Development build -> ./feedmatrix (Qt 6 development files and nimqt needed, see README.md).
#
# Input:  the sources; more options for nim as arguments; $QMAKE_PATH and $NIMCACHE if set.
# Output: ./feedmatrix
set -euo pipefail
cd "$(dirname "$0")/.."
export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"
NIMQT_DIR=$(nimble path nimqt)
nim cpp -d:release --hints:off --path:"$NIMQT_DIR" --nimcache:"${NIMCACHE:-$HOME/.cache/nim/feedmatrix_wayland_d}" -o:feedmatrix "$@" src/feedmatrix.nim
