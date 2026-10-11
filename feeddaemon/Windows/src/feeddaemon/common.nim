## Process-wide constants, the two kernel events every thread waits on, paths and the log.
import std/[os, times]
import winim/lean
import feedproto
export feedproto.pipeName

const
  ServiceName* = "FeedDaemon"
  ServiceDisplay* = "Feed Daemon"
  MaxLogBytes = 512 * 1024

var
  stopEvent*: HANDLE   ## manual-reset: set once, on service stop / Ctrl+C
  wakeEvent*: HANDLE   ## auto-reset: the scheduler's "something changed" doorbell (also the fetch-done notify)
  consoleMode* = false

proc initEvents*() =
  stopEvent = CreateEventW(nil, TRUE, FALSE, nil)
  wakeEvent = CreateEventW(nil, FALSE, FALSE, nil)

proc dataDir*(): string =
  ## %ProgramData%\FeedDaemon (FEEDDAEMON_DATA overrides).
  let d = getEnv("FEEDDAEMON_DATA")
  if d.len > 0: d else: getEnv("ProgramData", r"C:\ProgramData") / "FeedDaemon"

proc logLine*(msg: string) =
  ## Best-effort append to feeddaemon.log (rotated to .old past 512 KB). Never raises.
  let line = now().format("yyyy-MM-dd HH:mm:ss") & "  " & msg
  if consoleMode: echo line
  try:
    createDir(dataDir())
    let path = dataDir() / "feeddaemon.log"
    if fileExists(path) and getFileSize(path) > MaxLogBytes:
      moveFile(path, path & ".old")
    let f = open(path, fmAppend)
    f.writeLine(line)
    f.close()
  except CatchableError: discard
