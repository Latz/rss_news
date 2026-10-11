#!/usr/bin/env bash
# Build as fast as possible for a quick check (no optimization, minimal checks).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

nim c -d:debug --app:console --hints:off --warnings:off --opt:none \
  --stackTrace:off --lineTrace:off --checks:off --debugger:off \
  -o:midashigawa-fast.exe src/midashigawa.nim
