version = "0.1.0"
author  = "Midashigawa"
description = "Standalone floating RSS/Atom ticker (Win32/Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["midashigawa"]

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
# feedcore (../../common/feedcore) is found via --path in the .nim.cfg files; it brings in winim, zippy and brotli
requires "zippy >= 0.10.0"  # pure-Nim gzip/deflate decompression
requires "brotli >= 0.1.0"  # vendors and statically compiles Brotli's C
requires "unittest2 >= 0.3.0"  # test runner (tests only)
                            # decoder -- no external DLL needed

task build, "Release build (smallest binary)":
  exec "nim c -d:release --opt:speed --app:gui --passL:-s -o:midashigawa.exe src/midashigawa.nim"

task debug, "Debug build with console":
  exec "nim c -d:debug --app:console -o:midashigawa-debug.exe src/midashigawa.nim"

task test, "Run the unit and integration test suites (the GUI ones need a Windows desktop session)":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src ../common/src"   # static check, see tools/nimalyzer.rules
  for f in ["test_config", "test_opml", "test_tickerlayout",
            "test_theme", "test_i18n",
            "test_system", "test_ticker", "test_dialogs"]:
    exec "nim c -r -d:debug --hints:off --app:console --path:tests -o:tests/" & f & ".exe tests/" & f & ".nim"

task pot, "Regenerate lang/midashigawa.pot from the tr/trf/trn/trc texts":
  exec "nim r tools/mkpot.nim"
