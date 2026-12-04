version       = "0.1.0"
author        = "Latz"
description   = "Shared source of PaperRadar and PaperDesk (types, scoring, repository, ingest, vault, Direct2D wrappers)"
license       = "MIT"
srcDir        = "src"

requires "nim >= 2.0.0"
requires "winim >= 3.9.0"

task test, "Run all tests":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims src"   # static check, see tools/nimalyzer.rules
  for f in ["t_scorer", "t_summarizer", "t_repo", "t_vault", "t_ingest", "t_topics", "t_cells", "t_openalex"]:
    exec "nim c -r --hint:Conf:off --hint:Link:off tests/" & f & ".nim"
