## Process-wide constants, the two kernel events every thread waits on, paths and the log.
import std/[os, times, locks]
import winim/lean
import feedproto
export feedproto.pipeName

const
  ServiceName* = "FeedDaemon"
  ServiceDisplay* = "Feed Daemon"
  ApiVersion* = 1             ## feeddaemon/API.md; bumped only for incompatible changes
  DaemonVersion* = "0.1.0"    ## keep in step with feeddaemon.nimble
  MaxLogBytes = 2 * 1024 * 1024

var
  stopEvent*: HANDLE   ## manual-reset: set once, on service stop / Ctrl+C
  wakeEvent*: HANDLE   ## auto-reset: the scheduler's "something changed" doorbell (also the fetch-done notify)
  consoleMode* = false

proc initEvents*() =
  stopEvent = CreateEventW(nil, TRUE, FALSE, nil)
  wakeEvent = CreateEventW(nil, FALSE, FALSE, nil)

proc dataDir*(): string =
  ## %ProgramData%\FeedDaemon (FEEDDAEMON_DATA overrides).
  let overrideDir = getEnv("FEEDDAEMON_DATA")
  if overrideDir.len > 0: overrideDir else: getEnv("ProgramData", r"C:\ProgramData") / "FeedDaemon"

var
  logLock: Lock
  logFile: File
  logBytes: int64
logLock.initLock()

const LogRingSize = 1000
var
  logRing: array[LogRingSize, string]   # the last lines, for the "log" action (guarded by logLock)
  logSeq: int64                         # number of lines ever logged; line n sits at logRing[n mod LogRingSize]

proc logTail*(since: int64): tuple[lines: seq[string], last: int64] =
  ## The lines logged after number `since` (0 = all kept ones, at most LogRingSize) and the number of the newest.
  {.cast(gcsafe).}:
    withLock logLock:
      result.last = logSeq
      for n in max(since, logSeq - LogRingSize) ..< logSeq: result.lines.add logRing[n mod LogRingSize]

proc logLine*(msg: string) =
  ## Best-effort append to feeddaemon.log (rotated to .old past 2 MB). Never raises. The file stays
  ## open between lines; lines from different threads do not interleave.
  let line = now().format("yyyy-MM-dd HH:mm:ss") & "  " & msg
  if consoleMode: echo line
  {.cast(gcsafe).}:
    withLock logLock:
      logRing[logSeq mod LogRingSize] = line
      inc logSeq
      try:
        let path = dataDir() / "feeddaemon.log"
        if logFile != nil and logBytes > MaxLogBytes:
          logFile.close()
          logFile = nil
          moveFile(path, path & ".old")
        if logFile == nil:
          createDir(dataDir())
          if fileExists(path) and getFileSize(path) > MaxLogBytes:
            moveFile(path, path & ".old")
          logFile = open(path, fmAppend)
          logBytes = getFileSize(path)
        logFile.writeLine(line)
        logFile.flushFile()
        logBytes += line.len + 2
      except CatchableError:
        if logFile != nil:
          try: logFile.close()
          except CatchableError: discard
          logFile = nil
