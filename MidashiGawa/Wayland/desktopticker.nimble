version       = "0.1.0"
author        = "DesktopTicker"
description   = "Standalone floating RSS/Atom ticker (Qt/Nim)"
license       = "MIT"
srcDir        = "src"
bin           = @["desktopticker"]

backend       = "cpp"

requires "nim >= 2.0.0"
requires "nimqt"
# feedcore (../../common/feedcore) is found via --path in src/desktopticker.nim.cfg; it brings in zippy and brotli
requires "zippy >= 0.10.0"
requires "brotli >= 0.1.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task test, "Run unit tests (pure logic only, no Qt/GUI required)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  exec "nim c -r -d:ssl --path:src --path:src/desktopticker --path:../common/src --path:../../common/feedcore/src --hints:off -o:tests/test_config tests/test_config.nim"
  exec "nim c -r --path:src --path:src/desktopticker --path:../common/src --path:../../common/feedcore/src --hints:off -o:tests/test_tickerlayout tests/test_tickerlayout.nim"
