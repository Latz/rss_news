version = "0.1.0"
author  = "latz"
description = "Mutation testing for Nim: mutates operators/literals, runs your tests, reports survivors"
license = "MIT"
srcDir  = "src"
bin     = @["nimmutate"]

requires "nim >= 2.0.0"

task test, "Run the test suites":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  for f in ["test_mutants", "test_e2e"]:
    exec "nim c -r -d:debug --hints:off --path:src -o:tests/" & f & ".exe tests/" & f & ".nim"
