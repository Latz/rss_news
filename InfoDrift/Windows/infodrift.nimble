version = "0.1.0"
author  = "InfoDrift"
description = "Standalone floating RSS/Atom ticker (Win32/Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["infodrift"]

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
requires "zippy >= 0.10.0"  # pure-Nim gzip/deflate decompression
requires "brotli >= 0.1.0"  # vendors and statically compiles Brotli's C
                            # decoder -- no external DLL needed

task build, "Release build (smallest binary)":
  exec "nim c -d:release --opt:speed --app:gui --passL:-s " &
       "--passC:\"-ffunction-sections -fdata-sections -fno-unwind-tables -fno-asynchronous-unwind-tables -fno-ident -fmerge-all-constants\" " &
       "--passL:-Wl,--gc-sections --passL:-Wl,--build-id=none -o:infodrift.exe src/infodrift.nim"

task debug, "Debug build with console":
  exec "nim c -d:debug --app:console -o:infodrift-debug.exe src/infodrift.nim"

task test, "Run the unit and integration test suites (the GUI ones need a Windows desktop session)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  for f in ["test_model", "test_feedparse", "test_config", "test_readlater", "test_feedlist", "test_opml", "test_tickerlayout", "test_fetcher",
            "test_charset", "test_htmlsanitize", "test_winhttp", "test_compression", "test_theme", "test_timefmt",
            "test_fetchflow", "test_gpu", "test_system", "test_ticker"]:
    exec "nim c -r -d:debug --hints:off --app:console --path:tests -o:tests/" & f & ".exe tests/" & f & ".nim"
