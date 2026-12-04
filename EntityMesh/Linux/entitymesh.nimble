version     = "0.1.0"
author      = "Latz"
description = "EntityMesh - news knowledge graph: entities and their relations as a force-directed graph (GTK 4 + Cairo/Pango)"
license     = "MIT"
srcDir      = "src"
bin         = @["entitymesh"]
binDir      = "build"

requires "nim >= 2.0.0"
# feedcore (../../common/feedcore), the shared code (../common), the HTTP backend and the feeddaemon client are found
# via --path (src/entitymesh.nim.cfg)
requires "zippy >= 0.10.0"     # gzip/deflate bodies
requires "brotli >= 0.1.0"     # Brotli bodies
requires "unittest2 >= 0.3.0"  # test runner (tests only)

# System libraries (development packages; the program finds them through pkg-config):
#   Debian / Ubuntu : libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev
#   Fedora          : gtk4-devel cairo-devel pango-devel openssl-devel
#   Arch            : gtk4 cairo pango openssl
# At run time: libgtk-4, libssl.so.3 (HTTPS) and libsqlite3.so.0 (loaded dynamically, no headers needed).

task build_release, "Release build (optimised for size, stripped)":
  exec "nim c -d:release --opt:speed --passL:-s -o:build/entitymesh src/entitymesh.nim"

task test, "Run the unit tests of the shared code (../common/tests)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  for t in ["extract", "graph", "store", "nav", "config", "cluster", "path", "overlay", "timeline", "listview"]:
    exec "nim c -r -d:release --hints:off --warnings:off -o:build/test_" & t & " ../common/tests/test_" & t & ".nim"

task install_user, "Install into ~/.local (program, .desktop file, icon)":
  exec "nimble build_release"
  exec "install -Dm755 build/entitymesh ~/.local/bin/entitymesh"
  exec "install -Dm644 de.latz.entitymesh.desktop ~/.local/share/applications/de.latz.entitymesh.desktop"
  exec "install -Dm644 de.latz.entitymesh.svg ~/.local/share/icons/hicolor/scalable/apps/de.latz.entitymesh.svg"
