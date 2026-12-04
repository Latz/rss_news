version = "0.1.0"
author  = "latz"
description = "WinHTTP client (GET/POST, proxy, conditional requests) - Windows backend of feedcore/http"
license = "MIT"
srcDir  = "src"

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
# feedcore (../../feedcore) is found via --path (compression, httptypes).

task test, "Run the tests":
  exec "nim e --hints:off ../../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  exec "nim c -r -d:debug --hints:off --app:console --path:src --path:../../feedcore/src -o:tests/test_winhttp.exe tests/test_winhttp.nim"
