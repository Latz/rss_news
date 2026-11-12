#!/usr/bin/env bash
# Tests without a desktop: the shared ones (../common/tests) on the Linux libraries and the Wayland parts.
set -euo pipefail
cd "$(dirname "$0")/.."
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/nim"
OUT="${TMPDIR:-/tmp}"
PATHS="--path:src --path:../common/src --path:../../common/feedcore/src --path:../../common/Linux/stdhttp/src --path:../../common/Linux/feeddaemonclient/src"
for name in test_core test_daemonfeed; do
  nim c -r -d:ssl --threads:on --mm:orc -d:useMalloc --hints:off $PATHS --nimcache:"$CACHE/gn_$name" -o:"$OUT/gn_$name" ../common/tests/$name.nim
done
nim c -r -d:debug --hints:off --nimcache:"$CACHE/gn_wl_test_wayland" -o:tests/test_wayland tests/test_wayland.nim
