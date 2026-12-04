version     = "0.1.0"
author      = "Latz"
description = "feeddaemon - background Windows service that fetches feeds for the desktop news apps"
license     = "MIT"
srcDir      = "src"
bin         = @["feeddaemon", "feeddaemonctl"]

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"
requires "brotli >= 0.1.0"

task build, "Release build, optimised for speed (feed parsing is about twice as fast as with --opt:size; the exe is larger)":
  exec "nim c -d:release --opt:speed --panics:on -d:noSignalHandler --passC:\"-flto -ffunction-sections -fdata-sections\" --passL:\"-flto -Wl,--gc-sections\" --app:console --passL:-s -o:feeddaemon.exe src/feeddaemon.nim"
  exec "nim c -d:release --opt:speed --panics:on -d:noSignalHandler --passC:\"-flto -ffunction-sections -fdata-sections\" --passL:\"-flto -Wl,--gc-sections\" --app:gui --passL:-s -o:feeddaemonctl.exe src/feeddaemonctl.nim"

task test, "End-to-end test: run the daemon in console mode and talk to it over the pipe":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  exec "nim c -d:debug --hints:off --app:console -o:tests/test_pipe.exe tests/test_pipe.nim"
  exec "nim c -d:release --hints:off --app:console -o:feeddaemon.exe src/feeddaemon.nim"
  exec r"tests\test_pipe.exe"  # cmd.exe reads "tests/..." as the command "tests" with a /switch

task testpy, "Robustness and politeness tests (Python 3 on the PATH as `python`), shared with the Linux daemon":
  exec "nim c -d:release --opt:speed --panics:on --hints:off --app:console -o:feeddaemon.exe src/feeddaemon.nim"
  exec r"python ..\common\tests\test_robust.py feeddaemon.exe"
  exec r"python ..\common\tests\test_polite.py feeddaemon.exe"
