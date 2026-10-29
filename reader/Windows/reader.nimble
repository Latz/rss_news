version = "0.1.0"
author  = "Reader"
description = "NewsBlur-style RSS reader (Win32/Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["reader"]

requires "nim >= 2.0.0"
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task debug, "Debug build with console":
  exec "nim c -d:debug --app:console -o:reader-debug.exe src/reader.nim"

task test, "Run the unit tests of ../common/tests":
  for name in ["test_store", "test_ingest"]:
    exec "nim c -r -d:debug --hints:off --app:console -o:../common/tests/" & name & ".exe ../common/tests/" & name & ".nim"
