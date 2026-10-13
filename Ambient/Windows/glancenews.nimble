version       = "0.1.0"
author        = "Latz"
description   = "GlanceNews - ambient single-headline RSS desktop widget"
license       = "MIT"
srcDir        = "src"
bin           = @["glancenews"]

requires "nim >= 2.0.0", "winim >= 3.9.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task release, "Build the optimized GUI binary":
  exec "nim c -d:release -d:danger --opt:size --mm:arc --threads:on --app:gui -d:strip -d:useMalloc --passL:-s -o:glancenews.exe src/glancenews.nim"

task test, "Run core logic tests":
  exec "nim c -r --mm:arc --threads:on --path:src --path:../common/src --path:../../common/feedcore/src --path:../../common/Windows/winhttp/src -o:tests/test_core.exe ../common/tests/test_core.nim"
