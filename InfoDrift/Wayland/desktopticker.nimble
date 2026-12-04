version       = "0.1.0"
author        = "DesktopTicker"
description   = "Standalone floating RSS/Atom ticker (Qt/Nim)"
license       = "MIT"
srcDir        = "src"
bin           = @["desktopticker"]

backend       = "cpp"

requires "nim >= 2.0.0"
requires "nimqt"

task test, "Run unit tests (pure logic only, no Qt/GUI required)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  exec "nim c -r -d:ssl --path:src --hints:off -o:tests/test_config tests/test_config.nim"
  exec "nim c -r -d:ssl --path:src --hints:off -o:tests/test_fetcher tests/test_fetcher.nim"
  exec "nim c -r --path:src --hints:off -o:tests/test_tickerlayout tests/test_tickerlayout.nim"
