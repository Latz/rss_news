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
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task test, "Run the unit tests":
  exec "nim c -r --hints:off -p:src tests/test_units.nim"
