version = "0.1.0"
author  = "DesktopTicker"
description = "Standalone floating RSS/Atom ticker (Win32/Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["desktopticker"]

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
requires "zippy >= 0.10.0"  # pure-Nim gzip/deflate decompression
requires "brotli >= 0.1.0"  # vendors and statically compiles Brotli's C
                            # decoder -- no external DLL needed

task build, "Release build (smallest binary)":
  exec "nim c -d:release --opt:size --app:gui --passL:-s -o:desktopticker.exe src/desktopticker.nim"

task debug, "Debug build with console":
  exec "nim c -d:debug --app:console -o:desktopticker-debug.exe src/desktopticker.nim"

task test, "Run the unit test suite":
  for f in ["test_model", "test_feedparse", "test_config", "test_tickerlayout", "test_fetcher",
            "test_charset", "test_htmlsanitize", "test_winhttp", "test_compression"]:
    exec "nim c -r -d:debug --hints:off --app:console -o:tests/" & f & ".exe tests/" & f & ".nim"
