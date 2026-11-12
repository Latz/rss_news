#!/usr/bin/env bash
# Release build -> ./myzel-release (optimised, stripped).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/qtflags.sh
nim cpp -d:release --opt:speed --stackTrace:off --lineTrace:off --hints:off --passL:-s "${QT_FLAGS[@]}" \
  --nimcache:"${NIMCACHE:-$HOME/.cache/nim/myzel_wayland_r}" -o:myzel-release src/mycel.nim
