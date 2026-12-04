version = "0.1.0"
author  = "latz"
description = "Shared RSS/Atom loader: fetch, decode, parse, schedule (Nim)"
license = "MIT"
srcDir  = "src"

requires "nim >= 2.0.0"
requires "zippy >= 0.10.0"  # pure-Nim gzip/deflate decompression
requires "unittest2 >= 0.3.0"  # test runner (tests only)
requires "brotli >= 0.1.0"  # statically compiled Brotli decoder
# No platform-specific code: the HTTP transport comes from the program (winhttp_backend / stdhttp_backend).

task test, "Run the test suites":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  for f in ["test_feedparse", "test_fetcher", "test_charset", "test_compression", "test_htmlsanitize", "test_fetchflow", "test_features", "test_statestore", "test_seenstore", "test_jsonfields", "test_feedrules", "test_regressions", "test_coverage", "test_fastxml", "test_opml"]:
    exec "nim c -r -d:debug -d:ssl --hints:off --app:console --path:src --path:tests -o:tests/" & f & ".exe tests/" & f & ".nim"
