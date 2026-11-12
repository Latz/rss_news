#!/usr/bin/env bash
# Tests without a desktop: the shared ones (../common/tests) on the Linux libraries and the Wayland parts (Qt offscreen).
set -euo pipefail
cd "$(dirname "$0")/.."
export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"
NIMQT_DIR=$(nimble path nimqt)
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/nim"
OUT="${TMPDIR:-/tmp}"
PATHS="--path:../common/src --path:../../common/feedcore/src --path:../../common/Linux/stdhttp/src --path:../../common/Linux/feeddaemonclient/src"
for name in test_core test_infra test_boardview; do
  nim c -r -d:debug -d:ssl --threads:on --hints:off $PATHS --nimcache:"$CACHE/nb_$name" -o:"$OUT/nb_$name" ../common/tests/$name.nim
done
nim cpp -d:debug --hints:off --path:"$NIMQT_DIR" --nimcache:"$CACHE/nb_wl_test_wayland" -o:tests/test_wayland tests/test_wayland.nim
QT_QPA_PLATFORM=offscreen tests/test_wayland
