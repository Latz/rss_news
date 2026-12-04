version     = "0.1.0"
author      = "Latz"
description = "NewsGist - deterministic extractive summaries of news articles with a compression slider (Direct2D)"
license     = "MIT"
srcDir      = "src"
bin         = @["newsgist"]

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"
requires "brotli >= 0.1.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task test, "Runs the unit tests of the shared engine":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  for t in ["engine", "controls"]:
    exec "nim c -r -d:release --hints:off --app:console --nimcache:build/cache_test_" & t & " ../common/tests/test_" & t & ".nim"
