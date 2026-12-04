version = "0.1.0"
author  = "Reader"
description = "Dense, keyboard-first RSS reader in the SignalGrid style (Win32 + Direct2D, Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["reader"]

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task release, "Release build (size opts, section GC); nimble build ignores a task named build":
  exec "nim c -d:release --opt:size --app:gui --panics:on --passC:-flto --passL:-flto --passL:-s -d:noSignalHandler --stackTrace:off --lineTrace:off --passC:-ffunction-sections --passC:-fdata-sections --passL:-Wl,--gc-sections -o:reader.exe src/reader.nim"

task debug, "Debug build with console":
  exec "nim c -d:debug --app:gui -o:reader-debug.exe src/reader.nim"

task test, "Run the unit tests of ../common/tests and tests":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  for name in ["test_store", "test_ingest", "test_queries", "test_opml", "test_refresh", "test_perf", "test_edge_cases", "test_feedsfile"]:
    exec "nim c -r -d:debug --hints:off --app:console -o:../common/tests/" & name & ".exe ../common/tests/" & name & ".nim"
  exec "nim c -r -d:debug --hints:off --app:console -o:tests/test_cmdline.exe tests/test_cmdline.nim"
  exec "nim c -r -d:debug --hints:off --app:console -o:tests/test_prefs.exe tests/test_prefs.nim"
  exec "nim c -r -d:debug --hints:off --app:console -o:tests/test_app.exe tests/test_app.nim"
  exec "nim c -d:debug --hints:off --app:gui -o:tests/reader_smoke.exe src/reader.nim"   # the real window, driven by the smoke test (needs a desktop session)
  exec "nim c -r -d:debug --hints:off --app:console -o:tests/test_smoke.exe tests/test_smoke.nim"
