#!/usr/bin/env bash
# The unit tests of the shared code (../common/tests, with its nim.cfg); they need no desktop. The window itself:
# ENTITYMESH_SCREENSHOT=<file.png> [ENTITYMESH_SCREENSHOT_MS=5000] ./entitymesh saves a picture of it and quits.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
for t in extract graph store nav config cluster path overlay timeline listview byline hints; do
  nim c -r -d:release --hints:off --warnings:off \
    --nimcache:"${XDG_CACHE_HOME:-$HOME/.cache}/nim/entitymesh_wl_test_$t" -o:build/test_$t ../common/tests/test_$t.nim
done
