version       = "0.1.0"
author        = "Latz"
description   = "ReleaseRadar: software release and changelog monitor in the system tray (Nim + Direct2D)"
license       = "MIT"
srcDir        = "src"
bin           = @["releaseradar"]

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"
requires "brotli >= 0.1.0"

task test, "Run all tests":
  for f in ["t_classify", "t_store", "t_ingest", "t_render"]:
    exec "nim c -r --hint:Conf:off --hint:Link:off tests/" & f & ".nim"
