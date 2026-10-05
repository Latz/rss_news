version       = "0.1.0"
author        = "Latz"
description   = "GlanceNews - ambient single-headline RSS desktop widget"
license       = "MIT"
srcDir        = "src"
bin           = @["glancenews"]

requires "nim >= 2.0.0", "winim >= 3.9.0"

task release, "Build the optimized GUI binary":
  exec "nim c -d:release -d:danger --opt:size --mm:arc --threads:on --app:gui -d:strip -d:useMalloc --passL:-s -o:glancenews.exe src/glancenews.nim"

task test, "Run core logic tests":
  exec "nim c -r --mm:arc --threads:on tests/test_core.nim"
