version = "0.1.0"
author  = "latz"
description = "Direct2D / DirectWrite / DirectComposition bindings (hand-written COM vtables) shared by MidashiGawa and Newsboard"
license = "MIT"
srcDir  = "src"

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
requires "unittest2 >= 0.3.0"

task test, "Run the tests (needs a Windows desktop session)":
  exec "nim e --hints:off ../../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  exec "nim c -r -d:debug --hints:off --app:console --path:src -o:tests/test_gpu.exe tests/test_gpu.nim"
