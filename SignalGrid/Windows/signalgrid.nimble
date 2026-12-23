version       = "0.1.0"
author        = "Latz"
description   = "Keyboard-first, ultra-dense RSS/Atom terminal (Win32 + Direct2D)"
license       = "MIT"
srcDir        = "src"
bin           = @["signalgrid"]
binDir        = "build"

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"   # feedcore: gzip/deflate
requires "brotli >= 0.1.0"   # feedcore: Brotli
requires "regex >= 0.24.0"

task release, "optimised GUI build":
  exec "nim c -d:release --app:gui -d:strip --opt:speed src/signalgrid.nim"
