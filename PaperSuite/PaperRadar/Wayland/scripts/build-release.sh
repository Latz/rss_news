#!/usr/bin/env bash
# Release build -> ./paperradar-release (optimised, stripped) (Qt 6 development files needed, see README.md).
set -euo pipefail
cd "$(dirname "$0")/.."
source ../../common/Wayland/qtflags.sh
nim cpp -d:release --opt:speed --stackTrace:off --lineTrace:off --passL:-s --hints:off "${QT_FLAGS[@]}" --nimcache:"${NIMCACHE:-$HOME/.cache/nim/paperradar_wayland_build-release}" -o:paperradar-release "$@" src/paperradar.nim
