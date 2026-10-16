version       = "0.1.0"
author        = "Latz"
description   = "PaperRadar: scientific literature and patent monitor, a dense Direct2D terminal on the shared feed daemon (Nim)"
license       = "MIT"
srcDir        = "src"
bin           = @["paperradar"]

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"

task test, "Run all tests":
  for f in ["t_scorer", "t_summarizer", "t_model", "t_repo", "t_vault", "t_ingest", "t_topics"]:
    exec "nim c -r --hint:Conf:off --hint:Link:off tests/" & f & ".nim"
