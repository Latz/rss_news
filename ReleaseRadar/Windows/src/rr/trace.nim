## Diagnostic trace to a file, compiled in only with -d:rrTrace (path from the RR_TRACE environment variable).
when defined(rrTrace):
  import std/[os, times]
  proc trace*(msg: string) =
    let path = getEnv("RR_TRACE")
    if path.len == 0: return
    let f = open(path, fmAppend)
    f.writeLine(now().format("HH:mm:ss'.'fff"), " ", msg)
    f.close()
else:
  template trace*(msg: string) = discard
