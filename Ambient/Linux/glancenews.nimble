version     = "0.1.0"
author      = "Latz"
description = "GlanceNews - ambient single-headline RSS desktop widget (GTK 4 + Cairo/Pango)"
license     = "MIT"
srcDir      = "src"
bin         = @["glancenews"]
binDir      = "build"

requires "nim >= 2.0.0"
# feedcore (../../common/feedcore), the shared code (../common), the HTTP backend and the feeddaemon client are found
# via --path (src/glancenews.nim.cfg)
requires "regex >= 0.24.0"
requires "zippy >= 0.10.0"     # gzip/deflate bodies
requires "brotli >= 0.1.0"     # Brotli bodies
requires "unittest2 >= 0.3.0"  # test runner (tests only)

# System libraries (development packages; the program finds them through pkg-config):
#   Debian / Ubuntu : libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev
#   Fedora          : gtk4-devel cairo-devel pango-devel openssl-devel
#   Arch            : gtk4 cairo pango openssl
# At run time: libgtk-4 and libssl.so.3 (HTTPS).

task build_release, "Release build (optimised for size, stripped)":
  exec "nim c -d:release --opt:speed --passL:-s -o:build/glancenews src/glancenews.nim"

task test, "Run the unit tests of the shared code (../common/tests)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  let paths = "--path:src --path:../common/src --path:../../common/feedcore/src --path:../../common/Linux/stdhttp/src --path:../../common/feeddaemonclient/src"
  for t in ["test_core", "test_daemonfeed"]:
    exec "nim c -r -d:ssl --threads:on --mm:orc -d:useMalloc --hints:off " & paths & " -o:build/" & t & " ../common/tests/" & t & ".nim"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "nimble build_release"
  exec "install -Dm755 build/glancenews ~/.local/bin/glancenews"
  exec "install -Dm644 de.latz.glancenews.desktop ~/.local/share/applications/de.latz.glancenews.desktop"
  exec "install -Dm644 de.latz.glancenews.svg ~/.local/share/icons/hicolor/scalable/apps/de.latz.glancenews.svg"
