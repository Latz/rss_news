# Package
version       = "0.1.0"
author        = "Latz"
description   = "Papercut - the anti-scroll RSS newspaper"
license       = "MIT"
srcDir        = "src"
bin           = @["papercut"]

# Dependencies
requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"   # feedcore: gzip/deflate
requires "brotli >= 0.1.0"   # feedcore: Brotli
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task test, "Run the unit tests":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  exec "nim c -r --hints:off -p:src tests/test_units.nim"
