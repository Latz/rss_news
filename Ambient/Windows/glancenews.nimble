version       = "0.1.0"
author        = "Latz"
description   = "GlanceNews - ambient single-headline RSS desktop widget"
license       = "MIT"
srcDir        = "src"
bin           = @["glancenews"]

requires "nim >= 2.0.0", "winim >= 3.9.0"
requires "zippy >= 0.10.0"   # feedcore: gzip/deflate
requires "brotli >= 0.1.0"   # feedcore: Brotli
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task release, "Build the optimized GUI binary":
  exec "nim c -d:release -d:danger --opt:speed --mm:arc --threads:on --app:gui -d:strip -d:useMalloc --passL:-s -o:glancenews.exe src/glancenews.nim"

task test, "Run the shared core tests (../common/tests)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  let paths = "--path:src --path:../common/src --path:../../common/feedcore/src --path:../../common/Windows/winhttp/src --path:../../common/feeddaemonclient/src"
  for t in ["test_core", "test_daemonfeed"]:
    exec "nim c -r --mm:arc --threads:on " & paths & " -o:tests/" & t & ".exe ../common/tests/" & t & ".nim"
