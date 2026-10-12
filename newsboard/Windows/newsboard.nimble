version = "0.1.0"
author  = "Newsboard"
description = "Calm RSS/Atom news board with optional AI prioritisation (Win32/Nim)"
license = "MIT"
srcDir  = "src"
bin     = @["newsboard"]

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
# feedcore (../../common/feedcore) is found via --path (newsboard.nim.cfg); it brings in winim, zippy and brotli
requires "zippy >= 0.10.0"  # gzip/deflate
requires "brotli >= 0.1.0"  # Brotli decoder, statically compiled
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task build, "Release build (smallest binary: size opts, LTO, section GC, no unwind tables)":
  exec "nim c -d:release --opt:size --app:gui --passL:-s -d:noSignalHandler --stackTrace:off --lineTrace:off --passC:-flto --passC:-ffunction-sections --passC:-fdata-sections --passC:-fno-asynchronous-unwind-tables --passC:-fno-unwind-tables --passL:-flto --passL:-Wl,--gc-sections -o:newsboard.exe src/newsboard.nim"

task pot, "Regenerate the translation template lang/newsboard.pot from the source":
  exec "nim r tools/mkpot.nim"

task debug, "Debug build with console":
  exec "nim c -d:debug --app:console -o:newsboard-debug.exe src/newsboard.nim"

task test, "Run the unit tests":
  exec "nim c -r -d:debug --hints:off --app:console --path:src --path:../../common/feedcore/src --path:../../common/Windows/winhttp/src --path:../../common/Windows/winsys/src --path:../../common/Windows/gpu/src --path:../../common/Windows/feeddaemonclient/src -o:tests/test_core.exe tests/test_core.nim"
  exec "nim c -r -d:debug --hints:off --app:console --path:src --path:../../common/feedcore/src --path:../../common/Windows/winhttp/src --path:../../common/Windows/winsys/src --path:../../common/Windows/gpu/src --path:../../common/Windows/feeddaemonclient/src -o:tests/test_infra.exe tests/test_infra.nim"
  exec "nim c -r -d:debug --hints:off --app:console --path:src --path:../../common/feedcore/src --path:../../common/Windows/winhttp/src --path:../../common/Windows/winsys/src --path:../../common/Windows/gpu/src --path:../../common/Windows/feeddaemonclient/src -o:tests/test_daemon.exe tests/test_daemon.nim"
