version = "0.1.0"
author  = "Newsboard"
description = "Calm RSS/Atom news board with optional AI prioritisation (GTK 4 / Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["newsboard"]

requires "nim >= 2.0.0"
# feedcore (../../common/feedcore) is found via --path (src/newsboard.nim.cfg); it brings in zippy and brotli
requires "zippy >= 0.10.0"  # gzip/deflate
requires "brotli >= 0.1.0"  # Brotli decoder, statically compiled
requires "unittest2 >= 0.3.0"  # test runner (tests only)

# System libraries (development packages; the program finds them through pkg-config):
#   Debian / Ubuntu : libgtk-4-dev libcairo2-dev libpango1.0-dev libgdk-pixbuf-2.0-dev libssl-dev
#   Fedora          : gtk4-devel cairo-devel pango-devel gdk-pixbuf2-devel openssl-devel
#   Arch            : gtk4 cairo pango gdk-pixbuf2 openssl
# At run time: libgtk-4, libssl.so.3, and a GdkPixbuf loader for the picture formats you want (JPEG/PNG are built in).

const Paths = "--path:src --path:../common/src --path:../../common/feedcore/src --path:../../common/Linux/stdhttp/src --path:../../common/feeddaemonclient/src --path:../../common/Linux/gtk4/src"

task build, "Release build (optimised for size, stripped)":
  exec "nim c -d:release --opt:speed -d:ssl --threads:on -d:useMalloc --passL:-s -o:newsboard src/newsboard.nim"

task debug, "Debug build":
  exec "nim c -d:debug -d:ssl --threads:on -d:useMalloc -o:newsboard-debug src/newsboard.nim"

task pot, "Regenerate the translation template ../common/lang/newsboard.pot from the source":
  exec "nim r ../common/tools/mkpot.nim"

task test, "Run the unit tests (the shared ones from ../common/tests)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  for name in ["test_core", "test_infra", "test_boardview"]:
    exec "nim c -r -d:debug -d:ssl --threads:on --hints:off --app:console " & Paths & " -o:" & name & " ../common/tests/" & name & ".nim"
  exec "nim c -r -d:debug -d:ssl --threads:on --hints:off --app:console " & Paths & " -o:test_socket ../../common/feeddaemonclient/tests/test_socket.nim"
  exec "nim c -r -d:debug -d:ssl --threads:on --hints:off --app:console " & Paths & " -o:test_remote_live ../../common/feeddaemonclient/tests/test_remote_live.nim"

task install_user, "Install into ~/.local (program, .desktop file, icon, translations)":
  exec "nimble build"
  exec "install -Dm755 newsboard ~/.local/bin/newsboard"
  exec "install -Dm644 de.latz.newsboard.desktop ~/.local/share/applications/de.latz.newsboard.desktop"
  exec "install -Dm644 de.latz.newsboard.svg ~/.local/share/icons/hicolor/scalable/apps/de.latz.newsboard.svg"
