version = "0.1.0"
author  = "latz"
description = "Feed discovery for a website (a Nim port of feed-seeker's strategies, without deep search)"
license = "MIT"
srcDir  = "src"

requires "nim >= 2.0.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)
# Uses feedcore (../feedcore/src) and the program's HTTP transport, like feedcore itself: see tests/nim.cfg.

task test, "Run the test suites":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  for f in ["test_candidates", "test_seek"]:
    exec "nim c -r -d:debug --hints:off --app:console -o:tests/" & f & ".exe tests/" & f & ".nim"

task tool, "Build tools/seek.exe (prints the feeds of a site)":
  exec "nim c -d:release --hints:off --app:console -o:tools/seek.exe tools/seek.nim"
