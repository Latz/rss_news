#!/usr/bin/env bash
# Development build -> ./entitymesh (Qt 6 development files and nimqt needed, see README.md).
set -euo pipefail
cd "$(dirname "$0")/.."
export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"
NIMQT_DIR=$(nimble path nimqt)
nim cpp -d:release --hints:off --path:"$NIMQT_DIR" --nimcache:"${NIMCACHE:-$HOME/.cache/nim/entitymesh_wayland_d}" -o:entitymesh "$@" src/entitymesh.nim
