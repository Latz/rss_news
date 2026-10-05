version = "0.1.0"
author  = "latz"
description = "WinHTTP client (GET/POST, proxy, conditional requests) - Windows backend of feedcore/http"
license = "MIT"
srcDir  = "src"

requires "nim >= 2.0.0"
requires "winim >= 3.0.0"
# feedcore (../../common/feedcore) is found via --path (compression, httptypes).

task test, "Run the tests":
  exec "nim c -r -d:debug --hints:off --app:console --path:src --path:../../common/feedcore/src -o:tests/test_winhttp.exe tests/test_winhttp.nim"
