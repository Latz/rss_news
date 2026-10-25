#!/usr/bin/env bash
# Optimized-for-size release build. scripts/build.sh (the dev build,
# output "desktopticker") is untouched by this -- this produces a
# separate "desktopticker-release" binary so neither script clobbers the
# other's output.
set -euo pipefail
cd "$(dirname "$0")/.."

export QMAKE_PATH="${QMAKE_PATH:-$(command -v qmake6 || command -v qmake)}"

NIMQT_DIR=$(nimble path nimqt)
# --exceptions:goto was tried and dropped: it changes how Nim
# value-initializes imported C++ objects (`Type var{}` instead of leaving
# construction to the type), which breaks on Qt types with no default
# constructor (e.g. QFontMetrics, used in tickerwindow.nim) -- confirmed
# by bisecting the flags, not guessed.
#
# -ffunction-sections/-fdata-sections + --gc-sections: lets the linker
# drop unused functions/data at function granularity rather than whole
# translation units -- real savings here since nimqt generates many thin
# per-method wrapper functions this app never calls. -flto adds
# cross-translation-unit dead-code elimination on top; both were verified
# empirically (size compared, binary actually launched and its rendering
# visually checked, not just "it compiled") before keeping them -- LTO in
# particular is exactly the kind of change that can silently miscompile
# C++/Qt interop. 792K -> 784K -> 695K across the two.
nim cpp -d:release -d:danger -d:ssl --opt:speed --panics:on \
  --passC:"-ffunction-sections -fdata-sections -flto" \
  --passL:"-Wl,--gc-sections -flto -s" \
  --path:"$NIMQT_DIR" -o:desktopticker-release src/desktopticker.nim

strip --strip-all desktopticker-release

ls -la desktopticker-release
