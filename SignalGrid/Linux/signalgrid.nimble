version     = "0.1.0"
author      = "Latz"
description = "Keyboard-first, ultra-dense RSS/Atom terminal (GTK 4 + Cairo/Pango)"
license     = "MIT"
srcDir      = "src"
bin         = @["signalgrid"]
binDir      = "build"

requires "nim >= 2.0.0"
# feedcore (../../common/feedcore), the HTTP backend and the feeddaemon client are found via --path (src/signalgrid.nim.cfg)
requires "regex >= 0.24.0"
requires "zippy >= 0.10.0"     # gzip/deflate bodies
requires "brotli >= 0.1.0"     # Brotli bodies

# System libraries (development packages; the program finds them through pkg-config):
#   Debian / Ubuntu : libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev
#   Fedora          : gtk4-devel cairo-devel pango-devel openssl-devel
#   Arch            : gtk4 cairo pango openssl
# At run time: libgtk-4 and libssl.so.3 (HTTPS).

task build_release, "Release build (optimised for size, stripped)":
  exec "nim c -d:release --opt:speed --passL:-s -o:build/signalgrid src/signalgrid.nim"

task test, "Run the unit tests of the shared code (../common/tests)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  exec "nim c -r -d:ssl --threads:on -d:useMalloc --hints:off --path:src --path:../common/src --path:../../common/feedcore/src --path:../../common/Linux/stdhttp/src -o:build/test_ai ../common/tests/test_ai.nim"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "nimble build_release"
  exec "install -Dm755 build/signalgrid ~/.local/bin/signalgrid"
  exec "install -Dm644 de.latz.signalgrid.desktop ~/.local/share/applications/de.latz.signalgrid.desktop"
  exec "install -Dm644 de.latz.signalgrid.svg ~/.local/share/icons/hicolor/scalable/apps/de.latz.signalgrid.svg"
