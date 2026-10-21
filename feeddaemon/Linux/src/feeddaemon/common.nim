## Process-wide state: data/runtime paths, the log, and the three signals every thread watches
## (stop, scheduler wake-up, "new data" generation for the push streams), each backed by an eventfd.
import std/[os, times, atomics, locks, posix]

const
  ServiceName* = "FeedDaemon"
  MaxLogBytes = 2 * 1024 * 1024

# eventfds instead of polled flags: a sleeping thread sits in poll(2) and costs nothing until it is
# woken. write(2) is async-signal-safe, so requestStop works from the signal handler.
proc eventfd(initval: cuint, flags: cint): cint {.importc, header: "<sys/eventfd.h>".}
var
  EFD_NONBLOCK {.importc, header: "<sys/eventfd.h>".}: cint
  EFD_CLOEXEC {.importc, header: "<sys/eventfd.h>".}: cint

proc newEventFd(): cint = eventfd(0, EFD_NONBLOCK or EFD_CLOEXEC)

proc kick(fd: cint) =
  var one = 1'u64
  discard write(fd, addr one, 8)

proc drain(fd: cint): bool =
  ## true if the eventfd was signalled since the last drain.
  var n: uint64
  read(fd, addr n, 8) == 8

let
  stopFd = newEventFd()   # signalled once, never drained: stays readable
  wakeFd = newEventFd()   # scheduler wake-up (register, refresh, new deliveries)
  dataFd* = newEventFd()  # "new data" for the push streams; drained by the async loop in server.nim

var
  consoleMode* = false
  stopFlag: Atomic[bool]
  dataGen: Atomic[int]

proc requestStop*() =
  stopFlag.store(true)
  kick(stopFd)
proc stopping*(): bool = stopFlag.load()
proc stopFdValue*(): cint = stopFd

proc signalWake*() = kick(wakeFd)

proc bumpData*() =
  discard dataGen.fetchAdd(1)
  kick(dataFd)
proc dataGeneration*(): int = dataGen.load()

proc drainFd*(fd: cint) = discard drain(fd)

proc sleepUnlessWoken*(ms: int64, wake = true) =
  ## Sleeps up to `ms` (-1 = indefinitely); returns early on stop or, if `wake`, on signalWake.
  if stopping(): return
  var fds = [TPollfd(fd: stopFd, events: POLLIN), TPollfd(fd: wakeFd, events: POLLIN)]
  let n = if wake: 2 else: 1
  discard poll(addr fds[0], Tnfds(n), cint(min(ms, int64(high(cint)))))
  if wake: discard drain(wakeFd)

proc sdNotify*(state: string) =
  ## systemd readiness protocol: one datagram to $NOTIFY_SOCKET (a path, or "@name" for the abstract namespace).
  ## No-op outside systemd; never raises.
  let path = getEnv("NOTIFY_SOCKET")
  if path.len == 0 or path.len >= 108: return
  let fd = socket(AF_UNIX, SOCK_DGRAM or SOCK_CLOEXEC, 0)
  if fd == SocketHandle(-1): return
  var sa: Sockaddr_un
  sa.sun_family = TSa_Family(AF_UNIX)
  for i, c in path: sa.sun_path[i] = c
  if path[0] == '@': sa.sun_path[0] = '\0'
  discard sendto(fd, cast[pointer](state.cstring), state.len, 0, cast[ptr SockAddr](addr sa), SockLen(sizeof(sa.sun_family) + path.len))
  discard close(cint(fd))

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
