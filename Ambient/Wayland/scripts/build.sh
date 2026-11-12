#!/usr/bin/env bash
# Development build -> ./glancenews (Qt 6 and KF6 development files and nimqt needed, see README.md).
set -euo pipefail
cd "$(dirname "$0")/.."
export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"
NIMQT_DIR=$(nimble path nimqt)
nim cpp -d:release --hints:off --path:"$NIMQT_DIR" --nimcache:"${NIMCACHE:-$HOME/.cache/nim/glancenews_wayland_d}" -o:glancenews "$@" src/glancenews.nim
