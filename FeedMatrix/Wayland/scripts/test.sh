#!/usr/bin/env bash
# All tests that need no desktop: the shared store tests (../common/tests), the neutral command line, and the
# Wayland parts (Qt ones offscreen). scripts/e2e-test.sh drives the real window on a Plasma Wayland session.
#
# Input:  the sources and tests; $QMAKE_PATH if set.
# Output: the results on the console; stops with an error at the first test program that fails.
set -euo pipefail
cd "$(dirname "$0")/.."
export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"
NIMQT_DIR=$(nimble path nimqt)
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/nim"
for name in test_store test_ingest test_queries test_opml test_refresh test_perf test_edge_cases test_feedsfile; do
  nim c -r -d:debug --hints:off --nimcache:"$CACHE/feedmatrix_common_$name" -o:../common/tests/$name ../common/tests/$name.nim
done
# the neutral command-line logic (its test lives with the Windows tests; it needs nothing from Windows)
nim c -r -d:debug --hints:off --nimcache:"$CACHE/feedmatrix_cmdline" -o:"${TMPDIR:-/tmp}/feedmatrix_test_cmdline" ../Windows/tests/test_cmdline.nim
# settings.json read / write (prefs.nim, neutral as well)
nim c -r -d:debug --hints:off --nimcache:"$CACHE/feedmatrix_wl_test_prefs" -o:"${TMPDIR:-/tmp}/feedmatrix_test_prefs" tests/test_prefs.nim
nim c -r -d:debug --hints:off --nimcache:"$CACHE/feedmatrix_wl_test_desktop" -o:tests/test_desktop tests/test_desktop.nim
for name in test_keys test_qt; do
  nim cpp -d:debug --hints:off --path:"$NIMQT_DIR" --nimcache:"$CACHE/feedmatrix_wl_$name" -o:tests/$name tests/$name.nim
  QT_QPA_PLATFORM=offscreen tests/$name
done
