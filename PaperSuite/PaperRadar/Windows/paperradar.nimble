version       = "0.1.0"
author        = "Latz"
description   = "PaperRadar: scientific literature and patent monitor, a dense Direct2D terminal on the shared feed daemon (Nim)"
license       = "MIT"
srcDir        = "src"
bin           = @["paperradar"]

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"   # feedcore: gzip/deflate
requires "brotli >= 0.1.0"   # feedcore: Brotli

task test, "Run all tests":
  exec "nim e --hints:off ../../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  for f in ["t_model", "t_feedsmodel"]:
    exec "nim c -r --hint:Conf:off --hint:Link:off tests/" & f & ".nim"
