#!/usr/bin/env bash
# Development build -> ./myzel (Qt 6 development files needed, see README.md).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/qtflags.sh
nim cpp -d:release --hints:off "${QT_FLAGS[@]}" --nimcache:"${NIMCACHE:-$HOME/.cache/nim/myzel_wayland_d}" -o:myzel "$@" src/mycel.nim
