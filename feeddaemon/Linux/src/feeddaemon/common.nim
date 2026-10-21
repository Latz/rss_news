## Process-wide state: data/runtime paths, the log, and the three signals every thread watches
## (stop, scheduler wake-up, "new data" generation for the push streams), each backed by an eventfd.
import std/[os, times, atomics, locks, posix, monotimes, strutils]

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

# Long sleeps run on a CLOCK_BOOTTIME timerfd: poll(2)'s timeout counts CLOCK_MONOTONIC, which stands
# still while the machine is suspended, so after a resume the scheduler would oversleep by the time
# it was asleep. A boottime timer has expired by then and fires right at the resume.
type ItimerSpec {.importc: "struct itimerspec", header: "<sys/timerfd.h>".} = object
  it_interval, it_value: Timespec
proc timerfd_create(clockid, flags: cint): cint {.importc, header: "<sys/timerfd.h>".}
proc timerfd_settime(fd, flags: cint, newValue: ptr ItimerSpec, oldValue: pointer): cint {.importc, header: "<sys/timerfd.h>".}
var
  CLOCK_BOOTTIME {.importc, header: "<time.h>".}: cint
  TFD_NONBLOCK {.importc, header: "<sys/timerfd.h>".}: cint
  TFD_CLOEXEC {.importc, header: "<sys/timerfd.h>".}: cint
const BoottimeSleepMs {.intdefine.} = 60_000 # shorter sleeps are not worth a timer; their suspend skew is below the sleep itself

var
  sleepTimer {.threadvar.}: cint   # created on first use by the scheduler thread, the only sleeper
  sleepTimerReady {.threadvar.}: bool

# Network changes: a netlink route socket told about new addresses (DHCP lease, Wi-Fi/VPN up, resume),
# which is when feeds that failed while offline are worth retrying at once.
const
  NetlinkRoute = 0.cint
  RtmgrpIpv4Ifaddr = 0x10'u32
  RtmgrpIpv6Ifaddr = 0x100'u32
  RtmNewAddr = 20'u16
type SockaddrNl = object
  family: uint16
  pad: uint16
  pid: uint32
  groups: uint32
type NlMsgHdr = object
  len: uint32
  mtype: uint16
  flags: uint16
  seq: uint32
  pid: uint32

proc openNetlink(): cint =
  result = cint(socket(cint(16), SOCK_RAW or SOCK_CLOEXEC or O_NONBLOCK, NetlinkRoute)) # AF_NETLINK
  if result < 0: return -1
  var sa = SockaddrNl(family: 16, groups: RtmgrpIpv4Ifaddr or RtmgrpIpv6Ifaddr)
  if bindSocket(SocketHandle(result), cast[ptr SockAddr](addr sa), SockLen(sizeof(sa))) != 0:
    discard close(result)
    return -1

let netFd = openNetlink() # -1 if unavailable: the daemon then simply does not react to network changes
var netUp: Atomic[bool]

proc drainNetlink*() =
  ## Reads every queued address message; sets the "network up" flag if one announced a new address.
  if netFd < 0: return
  var buf: array[8192, byte]
  while true:
    let n = read(netFd, addr buf[0], buf.len)
    if n <= 0: return
    var off = 0
    while off + sizeof(NlMsgHdr) <= n:
      let h = cast[ptr NlMsgHdr](addr buf[off])
      if h.mtype == RtmNewAddr: netUp.store(true)
      if h.len < sizeof(NlMsgHdr).uint32: break
      off += int((h.len + 3) and not 3'u32)

proc takeNetUp*(): bool = netUp.exchange(false)

proc sleepUnlessWoken*(ms: int64, wake = true) =
  ## Sleeps up to `ms` (-1 = indefinitely); returns early on stop or, if `wake`, on signalWake or a
  ## new network address (see takeNetUp).
  if stopping(): return
  var fds: array[4, TPollfd]
  fds[0] = TPollfd(fd: stopFd, events: POLLIN)
  var n = 1
  if wake:
    fds[n] = TPollfd(fd: wakeFd, events: POLLIN)
    inc n
    if netFd >= 0:
      fds[n] = TPollfd(fd: netFd, events: POLLIN)
      inc n
  var timeout = cint(min(ms, int64(high(cint))))
  var timerIdx = -1
  if ms >= BoottimeSleepMs:
    if not sleepTimerReady:
      sleepTimer = timerfd_create(CLOCK_BOOTTIME, TFD_NONBLOCK or TFD_CLOEXEC)
      sleepTimerReady = true
    if sleepTimer >= 0:
      var spec = ItimerSpec(it_value: Timespec(tv_sec: posix.Time(ms div 1000), tv_nsec: clong((ms mod 1000) * 1_000_000)))
      if timerfd_settime(sleepTimer, 0, addr spec, nil) == 0:
        timerIdx = n
        fds[n] = TPollfd(fd: sleepTimer, events: POLLIN)
        inc n
        timeout = -1
  discard poll(addr fds[0], Tnfds(n), timeout)
  if timerIdx >= 0: discard drain(sleepTimer)
  if wake:
    discard drain(wakeFd)
    drainNetlink()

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

# Watchdog (WatchdogSec= in the unit). The async loop pings; it withholds the ping when the scheduler
# has been inside one round of work for longer than any round can legitimately take, so a stuck fetch
# gets the daemon restarted. A hung event loop pings nothing at all. Sleeping is not "busy".
const MaxBusyMs = 15 * 60 * 1000 # fetch cycle deadline (10 min) + stop grace + delivery, with slack
var busySince: Atomic[int64]     # monotonic ms at the start of the current round, 0 while idle

proc monoMs(): int64 = int64(getMonoTime().ticks div 1_000_000) + 1 # +1: never 0

proc markBusy*() = busySince.store(monoMs())
proc markIdle*() = busySince.store(0)
proc schedulerHealthy*(): bool =
  let b = busySince.load()
  b == 0 or monoMs() - b < MaxBusyMs

proc watchdogIntervalMs*(): int =
  ## Half of $WATCHDOG_USEC (the usual ping rate), 0 if systemd's watchdog is not enabled for this process.
  let usec = getEnv("WATCHDOG_USEC")
  if usec.len == 0: return 0
  let pid = getEnv("WATCHDOG_PID")
  if pid.len > 0 and pid != $getpid(): return 0
  try: max(1, parseInt(usec) div 2000)
  except ValueError: 0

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

type LogLevel* = enum lvInfo, lvWarn, lvError

var
  logLock: Lock
  logFile: File
  logBytes: int64
logLock.initLock()

# Under systemd stderr is the journal ($JOURNAL_STREAM names it): journald stamps, stores, rotates and
# filters the lines, so there the daemon writes only "<priority>message" lines to stderr and no file.
let toJournal = getEnv("JOURNAL_STREAM").len > 0

proc logLine*(msg: string, level = lvInfo) =
  ## Under journald: one priority-prefixed line on stderr. Otherwise a best-effort append to feeddaemon.log
  ## (rotated to .old past 2 MB). Never raises. The file stays open between lines; lines from different
  ## threads do not interleave.
  let line = now().format("yyyy-MM-dd HH:mm:ss") & "  " & msg
  if consoleMode: echo line
  {.cast(gcsafe).}:
    withLock logLock:
      if toJournal:
        try:
          let prio = case level
            of lvInfo: "<6>"
            of lvWarn: "<4>"
            of lvError: "<3>"
          stderr.write(prio & msg.replace('\n', ' ') & "\n")
          stderr.flushFile()
        except CatchableError: discard
        return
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
