#!/usr/bin/env bash
# Development build -> ./paperradar (Qt 6 development files needed, see README.md).
set -euo pipefail
cd "$(dirname "$0")/.."
source ../../common/Wayland/qtflags.sh
nim cpp -d:release --hints:off "${QT_FLAGS[@]}" --nimcache:"${NIMCACHE:-$HOME/.cache/nim/paperradar_wayland_build}" -o:paperradar "$@" src/paperradar.nim
