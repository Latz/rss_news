version = "0.1.0"
author  = "Latz"
description = "Dense, keyboard-first RSS reader in the SignalGrid style (Win32/Nim, glassui)"
license = "MIT"
srcDir  = "src"
bin     = @["reader2"]

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
requires "zippy >= 0.10.0"   # feedcore: gzip/deflate
requires "brotli >= 0.1.0"   # feedcore: Brotli
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task release, "Release build (size opts, section GC); nimble build ignores a task named build":
  exec "nim c -d:release --opt:size --app:gui --passL:-s -d:noSignalHandler --stackTrace:off --lineTrace:off --passC:-ffunction-sections --passC:-fdata-sections --passL:-Wl,--gc-sections -o:reader2.exe src/reader2.nim"

task debug, "Debug build with console":
  exec "nim c -d:debug --app:gui -o:reader2-debug.exe src/reader2.nim"

task test, "Run the unit tests of ../common/tests and tests":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  for name in ["test_fulltext", "test_grid"]:
    exec "nim c -r -d:debug --hints:off --app:console -o:../common/tests/" & name & ".exe ../common/tests/" & name & ".nim"
  for name in ["test_daemonfeed", "test_settings", "test_imageloader", "test_queues"]:
    exec "nim c -r -d:debug --hints:off --app:console -o:tests/" & name & ".exe tests/" & name & ".nim"
