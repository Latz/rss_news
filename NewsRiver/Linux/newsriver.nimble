version     = "0.1.0"
author      = "Latz"
description = "NewsRiver - horizontal multi-column RSS/Atom stream (GTK 4 + Cairo/Pango)"
license     = "MIT"
srcDir      = "src"
bin         = @["newsriver"]
binDir      = "build"

requires "nim >= 2.0.0"
# feedcore (../../common/feedcore), the shared code (../common), the HTTP backend and the feeddaemon client are found
# via --path (src/newsriver.nim.cfg)
requires "regex >= 0.24.0"
requires "zippy >= 0.10.0"     # gzip/deflate bodies
requires "brotli >= 0.1.0"     # Brotli bodies
requires "unittest2 >= 0.3.0"  # test runner (tests only)

# System libraries (development packages; the program finds them through pkg-config):
#   Debian / Ubuntu : libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev
#   Fedora          : gtk4-devel cairo-devel pango-devel openssl-devel
#   Arch            : gtk4 cairo pango openssl
# At run time: libgtk-4, libssl.so.3 (HTTPS) and libsqlite3.so.0 (loaded dynamically, no headers needed).

task build_release, "Release build (optimised for size, stripped)":
  exec "nim c -d:release --opt:size --passL:-s -o:build/newsriver src/newsriver.nim"

task test, "Run the unit tests of the shared code (../common/tests)":
  let paths = "--path:../common/src --path:../../common/feedcore/src --path:../../common/Linux/stdhttp/src --path:../../common/Linux/feeddaemonclient/src"
  exec "nim c -r -d:ssl --threads:on --mm:orc -d:useMalloc --hints:off " & paths & " -o:build/test_engine ../common/tests/test_engine.nim"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "nimble build_release"
  exec "install -Dm755 build/newsriver ~/.local/bin/newsriver"
  exec "install -Dm644 de.latz.newsriver.desktop ~/.local/share/applications/de.latz.newsriver.desktop"
  exec "install -Dm644 de.latz.newsriver.svg ~/.local/share/icons/hicolor/scalable/apps/de.latz.newsriver.svg"
