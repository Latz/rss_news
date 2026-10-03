version = "0.1.0"
author  = "Newsboard"
description = "Calm RSS/Atom news board with optional AI prioritisation (Win32/Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["newsboard"]

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
requires "zippy >= 0.10.0"  # gzip/deflate
requires "brotli >= 0.1.0"  # Brotli decoder, statically compiled

task build, "Release build (smallest binary)":
  exec "nim c -d:release --opt:size --app:gui --passL:-s -o:newsboard.exe src/newsboard.nim"

task debug, "Debug build with console":
  exec "nim c -d:debug --app:console -o:newsboard-debug.exe src/newsboard.nim"

task test, "Run the unit tests":
  exec "nim c -r -d:debug --hints:off --app:console --path:src -o:tests/test_core.exe tests/test_core.nim"
