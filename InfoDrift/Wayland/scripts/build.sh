#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"

NIMQT_DIR=$(nimble path nimqt)
nim cpp -d:release -d:ssl --path:"$NIMQT_DIR" -o:desktopticker src/desktopticker.nim
