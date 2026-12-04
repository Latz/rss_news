version     = "0.1.0"
author      = "Latz"
description = "EchoChamber - how differently do publishers cover the same story? (GTK 4 + Cairo/Pango)"
license     = "MIT"
srcDir      = "src"
bin         = @["echochamber"]
binDir      = "build"

requires "nim >= 2.0.0"
# feedcore (../../common/feedcore), the shared code (../common), the HTTP backend and the feeddaemon client are found
# via --path (src/echochamber.nim.cfg)
requires "zippy >= 0.10.0"     # gzip/deflate bodies
requires "brotli >= 0.1.0"     # Brotli bodies
requires "unittest2 >= 0.3.0"  # test runner (tests only)

# System libraries (development packages; the program finds them through pkg-config):
#   Debian / Ubuntu : libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev
#   Fedora          : gtk4-devel cairo-devel pango-devel openssl-devel
#   Arch            : gtk4 cairo pango openssl
# At run time: libgtk-4, libssl.so.3 (HTTPS) and libsqlite3.so.0 (loaded dynamically, no headers needed).

task build_release, "Release build (optimised for size, stripped)":
  exec "nim c -d:release --opt:speed --passL:-s -o:build/echochamber src/echochamber.nim"

task test, "Run the unit tests of the shared code (../common/tests)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  for t in ["scoring", "cluster", "contrast", "habits", "feedlist", "usage", "store", "aiclient"]:
    exec "nim c -r --hints:off --warnings:off -o:build/test_" & t & " ../common/tests/test_" & t & ".nim"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "nimble build_release"
  exec "install -Dm755 build/echochamber ~/.local/bin/echochamber"
  exec "install -Dm644 de.latz.echochamber.desktop ~/.local/share/applications/de.latz.echochamber.desktop"
  exec "install -Dm644 de.latz.echochamber.png ~/.local/share/icons/hicolor/256x256/apps/de.latz.echochamber.png"
