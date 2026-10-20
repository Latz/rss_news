## Process-wide state: data/runtime paths, the log, and the three flags every thread watches
## (stop, scheduler wake-up, "new data" generation for the push streams).
import std/[os, times, atomics, locks]

const
  ServiceName* = "FeedDaemon"
  MaxLogBytes = 2 * 1024 * 1024

var
  consoleMode* = false
  stopFlag: Atomic[bool]
  wakeFlag: Atomic[bool]
  dataGen: Atomic[int]

proc requestStop*() = stopFlag.store(true)
proc stopping*(): bool = stopFlag.load()

proc signalWake*() = wakeFlag.store(true)
proc takeWake*(): bool = wakeFlag.exchange(false)

proc bumpData*() = discard dataGen.fetchAdd(1)
proc dataGeneration*(): int = dataGen.load()

proc sleepUnlessWoken*(ms: int64, wake = true) =
  ## Sleeps up to `ms` (-1 = indefinitely) in short slices; returns early on stop or, if `wake`, on signalWake.
  var left = ms
  while not stopping():
    if wake and takeWake(): return
    if left == 0: return
    let step = if left < 0: 250'i64 else: min(left, 250'i64)
    sleep(int(step))
    if left > 0: left -= step

proc dataDir*(): string =
  ## ~/.local/share/feeddaemon (FEEDDAEMON_DATA overrides, then XDG_DATA_HOME).
  let d = getEnv("FEEDDAEMON_DATA")
  if d.len > 0: return d
  let x = getEnv("XDG_DATA_HOME")
  (if x.len > 0: x else: getHomeDir() / ".local" / "share") / "feeddaemon"

proc socketPath*(): string =
  ## $XDG_RUNTIME_DIR/feeddaemon.sock (FEEDDAEMON_SOCKET overrides).
  let s = getEnv("FEEDDAEMON_SOCKET")
  if s.len > 0: return s
  let r = getEnv("XDG_RUNTIME_DIR")
  (if r.len > 0: r else: getTempDir()) / "feeddaemon.sock"

var
  logLock: Lock
  logFile: File
  logBytes: int64
logLock.initLock()

proc logLine*(msg: string) =
  ## Best-effort append to feeddaemon.log (rotated to .old past 2 MB). Never raises. The file stays
  ## open between lines; lines from different threads do not interleave.
  let line = now().format("yyyy-MM-dd HH:mm:ss") & "  " & msg
  if consoleMode: echo line
  {.cast(gcsafe).}:
    withLock logLock:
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
        logBytes += line.len + 1
      except CatchableError:
        if logFile != nil:
          try: logFile.close()
          except CatchableError: discard
          logFile = nil
