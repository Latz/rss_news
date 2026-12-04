version = "0.1.0"
author  = "latz"
description = "Code shared by MidashiGawa for Windows and for Wayland (not by Newsboard)"
license = "MIT"
srcDir  = "src"

requires "nim >= 2.0.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)
# feedcore (../../common/feedcore) is found via --path in the apps' .nim.cfg files.

task test, "Run the test suites":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  for f in ["test_tickerlayout", "test_seenfile", "test_model"]:
    exec "nim c -r -d:debug -d:ssl --hints:off --app:console --path:src --path:../../common/feedcore/src -o:tests/" & f & ".exe tests/" & f & ".nim"
