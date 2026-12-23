version       = "0.1.0"
author        = "Latz"
description   = "PaperDesk: scientific literature monitor for the mouse, sidebar and cards on Direct2D (Nim)"
license       = "MIT"
srcDir        = "src"
bin           = @["paperdesk"]

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"   # feedcore: gzip/deflate
requires "brotli >= 0.1.0"   # feedcore: Brotli

task test, "Run all tests":
  exec "nim e --hints:off ../../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  for f in ["t_deskmodel"]:
    exec "nim c -r --hint:Conf:off --hint:Link:off tests/" & f & ".nim"
