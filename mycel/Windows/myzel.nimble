# Package
version       = "0.1.0"
author        = "Latz"
description   = "Myzel-Reader: RSS-Reader als lebendiges Pilznetz (Nim + Direct2D)"
license       = "MIT"
srcDir        = "."
bin           = @["myzel"]

# Dependencies
requires "nim >= 2.0.0"
requires "winim >= 3.9.0"
requires "zippy >= 0.10.0"   # feedcore: gzip/deflate
requires "brotli >= 0.1.0"   # feedcore: Brotli
requires "unittest2 >= 0.3.0"  # test runner (tests only)

task test, "Alle Tests ausfuehren":
  exec "nim e --hints:off ../../tools/nimalyzer_run.nims ."   # static check, see tools/nimalyzer.rules
  for f in ["t_feeds", "t_ingest", "t_remote", "t_daemon", "t_switch", "t_nodaemon", "t_db", "t_similarity", "t_cluster", "t_layout", "t_searchwork", "t_scene", "t_eventlog", "t_aging", "t_text", "t_edges", "t_scale", "t_dpi", "t_pointer", "t_quality"]:
    # Lasttest mit Optimierung (Debug-Build waere um Faktor ~20 langsamer)
    let flags = (if f == "t_scale": " -d:danger --app:console" else: "") & " -d:normalRot"
    exec "nim c -r --hints:off" & flags & " tests/" & f & ".nim"

task run, "Debug-Build starten":
  exec "nim c -r -d:debug myzel.nim"
