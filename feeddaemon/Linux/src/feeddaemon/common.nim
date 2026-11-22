## Process-wide state: data/runtime paths, the log, and the three signals every thread watches
## (stop, scheduler wake-up, "new data" generation for the push streams), each backed by an eventfd.
import std/[os, times, atomics, locks, posix, monotimes, strutils]

const
  ServiceName* = "FeedDaemon"
  ApiVersion* = 1             ## bumped only for incompatible changes; v1 grows by adding fields/actions
  DaemonVersion* = "0.1.0"    ## keep in step with feeddaemon.nimble
  UserAgent* = ServiceName & "/" & DaemonVersion
  MaxLogBytes = 2 * 1024 * 1024

# eventfds instead of polled flags: a sleeping thread sits in poll(2) and costs nothing until it is
# woken. write(2) is async-signal-safe, so requestStop works from the signal handler.
proc eventfd(initval: cuint, flags: cint): cint {.importc, header: "<sys/eventfd.h>".}
var
  EFD_NONBLOCK {.importc, header: "<sys/eventfd.h>".}: cint
  EFD_CLOEXEC {.importc, header: "<sys/eventfd.h>".}: cint

proc newEventFd(): cint = eventfd(0, EFD_NONBLOCK or EFD_CLOEXEC)

proc kick(eventFileDescriptor: cint) =
  var increment = 1'u64
  discard write(eventFileDescriptor, addr increment, 8)

proc drain(eventFileDescriptor: cint): bool =
  ## true if the eventfd was signalled since the last drain.
  var counter: uint64
  read(eventFileDescriptor, addr counter, 8) == 8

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

proc drainFd*(eventFileDescriptor: cint) = discard drain(eventFileDescriptor)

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
  var netlinkAddress = SockaddrNl(family: 16, groups: RtmgrpIpv4Ifaddr or RtmgrpIpv6Ifaddr)
  if bindSocket(SocketHandle(result), cast[ptr SockAddr](addr netlinkAddress), SockLen(sizeof(netlinkAddress))) != 0:
    discard close(result)
    return -1

let netFd = openNetlink() # -1 if unavailable: the daemon then simply does not react to network changes
var netUp: Atomic[bool]

proc drainNetlink*() =
  ## Reads every queued address message; sets the "network up" flag if one announced a new address.
  if netFd < 0: return
  var messageBuffer: array[8192, byte]
  while true:
    let bytesRead = read(netFd, addr messageBuffer[0], messageBuffer.len)
    if bytesRead <= 0: return
    var messageOffset = 0
    while messageOffset + sizeof(NlMsgHdr) <= bytesRead:
      let header = cast[ptr NlMsgHdr](addr messageBuffer[messageOffset])
      if header.mtype == RtmNewAddr: netUp.store(true)
      if header.len < sizeof(NlMsgHdr).uint32: break
      messageOffset += int((header.len + 3) and not 3'u32)

proc takeNetUp*(): bool = netUp.exchange(false)

proc sleepUnlessWoken*(ms: int64, wake = true) =
  ## Sleeps up to `ms` (-1 = indefinitely); returns early on stop or, if `wake`, on signalWake or a
  ## new network address (see takeNetUp).
  if stopping(): return
  var pollFds: array[4, TPollfd]
  pollFds[0] = TPollfd(fd: stopFd, events: POLLIN)
  var pollFdCount = 1
  if wake:
    pollFds[pollFdCount] = TPollfd(fd: wakeFd, events: POLLIN)
    inc pollFdCount
    if netFd >= 0:
      pollFds[pollFdCount] = TPollfd(fd: netFd, events: POLLIN)
      inc pollFdCount
  var pollTimeoutMs = cint(min(ms, int64(high(cint))))
  var timerPollIndex = -1
  if ms >= BoottimeSleepMs:
    if not sleepTimerReady:
      sleepTimer = timerfd_create(CLOCK_BOOTTIME, TFD_NONBLOCK or TFD_CLOEXEC)
      sleepTimerReady = true
    if sleepTimer >= 0:
      var timerSpec = ItimerSpec(it_value: Timespec(tv_sec: posix.Time(ms div 1000), tv_nsec: clong((ms mod 1000) * 1_000_000)))
      if timerfd_settime(sleepTimer, 0, addr timerSpec, nil) == 0:
        timerPollIndex = pollFdCount
        pollFds[pollFdCount] = TPollfd(fd: sleepTimer, events: POLLIN)
        inc pollFdCount
        pollTimeoutMs = -1
  discard poll(addr pollFds[0], Tnfds(pollFdCount), pollTimeoutMs)
  if timerPollIndex >= 0: discard drain(sleepTimer)
  if wake:
    discard drain(wakeFd)
    drainNetlink()

proc sdNotify*(state: string) =
  ## systemd readiness protocol: one datagram to $NOTIFY_SOCKET (a path, or "@name" for the abstract namespace).
  ## No-op outside systemd; never raises.
  let notifySocketPath = getEnv("NOTIFY_SOCKET")
  if notifySocketPath.len == 0 or notifySocketPath.len >= 108: return
  let notifySocket = socket(AF_UNIX, SOCK_DGRAM or SOCK_CLOEXEC, 0)
  if notifySocket == SocketHandle(-1): return
  var socketAddress: Sockaddr_un
  socketAddress.sun_family = TSa_Family(AF_UNIX)
  for index, character in notifySocketPath: socketAddress.sun_path[index] = character
  if notifySocketPath[0] == '@': socketAddress.sun_path[0] = '\0'
  discard sendto(notifySocket, cast[pointer](state.cstring), state.len, 0, cast[ptr SockAddr](addr socketAddress), SockLen(sizeof(socketAddress.sun_family) + notifySocketPath.len))
  discard close(cint(notifySocket))

# Watchdog (WatchdogSec= in the unit). The async loop pings; it withholds the ping when the scheduler
# has been inside one round of work for longer than any round can legitimately take, so a stuck fetch
# gets the daemon restarted. A hung event loop pings nothing at all. Sleeping is not "busy".
const MaxBusyMs = 15 * 60 * 1000 # fetch cycle deadline (10 min) + stop grace + delivery, with slack
var busySince: Atomic[int64]     # monotonic ms at the start of the current round, 0 while idle

proc monoMs(): int64 = int64(getMonoTime().ticks div 1_000_000) + 1 # +1: never 0

proc markBusy*() = busySince.store(monoMs())
proc markIdle*() = busySince.store(0)
proc schedulerHealthy*(): bool =
  let busySinceMs = busySince.load()
  busySinceMs == 0 or monoMs() - busySinceMs < MaxBusyMs

proc watchdogIntervalMs*(): int =
  ## Half of $WATCHDOG_USEC (the usual ping rate), 0 if systemd's watchdog is not enabled for this process.
  let watchdogUsec = getEnv("WATCHDOG_USEC")
  if watchdogUsec.len == 0: return 0
  let watchdogPid = getEnv("WATCHDOG_PID")
  if watchdogPid.len > 0 and watchdogPid != $getpid(): return 0
  try: max(1, parseInt(watchdogUsec) div 2000)
  except ValueError: 0

proc dataDir*(): string =
  ## ~/.local/share/feeddaemon (FEEDDAEMON_DATA overrides, then XDG_DATA_HOME).
  let overrideDir = getEnv("FEEDDAEMON_DATA")
  if overrideDir.len > 0: return overrideDir
  let xdgDataHome = getEnv("XDG_DATA_HOME")
  (if xdgDataHome.len > 0: xdgDataHome else: getHomeDir() / ".local" / "share") / "feeddaemon"

proc socketPath*(): string =
  ## $XDG_RUNTIME_DIR/feeddaemon.sock (FEEDDAEMON_SOCKET overrides).
  let overridePath = getEnv("FEEDDAEMON_SOCKET")
  if overridePath.len > 0: return overridePath
  let runtimeDir = getEnv("XDG_RUNTIME_DIR")
  (if runtimeDir.len > 0: runtimeDir else: getTempDir()) / "feeddaemon.sock"

type LogLevel* = enum lvInfo, lvWarn, lvError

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
      logRing[logSeq mod LogRingSize] = line
      inc logSeq
      if toJournal:
        try:
          let journalPriority = case level
            of lvInfo: "<6>"
            of lvWarn: "<4>"
            of lvError: "<3>"
          stderr.write(journalPriority & msg.replace('\n', ' ') & "\n")
          stderr.flushFile()
        except CatchableError: discard
        return
      try:
        let logPath = dataDir() / "feeddaemon.log"
        if logFile != nil and logBytes > MaxLogBytes:
          logFile.close()
          logFile = nil
          moveFile(logPath, logPath & ".old")
        if logFile == nil:
          createDir(dataDir())
          if fileExists(logPath) and getFileSize(logPath) > MaxLogBytes:
            moveFile(logPath, logPath & ".old")
          logFile = open(logPath, fmAppend)
          logBytes = getFileSize(logPath)
        logFile.writeLine(line)
        logFile.flushFile()
        logBytes += line.len + 1
      except CatchableError:
        if logFile != nil:
          try: logFile.close()
          except CatchableError: discard
          logFile = nil
