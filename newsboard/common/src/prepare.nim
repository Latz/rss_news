## Reads the daemon's feeds.db on a worker thread, so a big database never blocks the window: the rows become
## Headlines, the newest ones are kept, and the UI thread is woken with the result (same pattern as aithread).
## Also `wakeLater`: a delayed wake-up, so the UI thread can work through a long job in slices between its input.
import std/os
import ./[model, store, daemonfeed, platform]

type
  PrepArgs = object
    afterRowid: int64
    path: string
    keep: int
    notifyHwnd: int
    notifyMsg: uint32
  PrepOutcome* = object
    ok*: bool
    headlines*: seq[Headline]   # newest first, at most `keep`
    lastRowid*: int64           # of everything read, also of the rows that were cut

var prepChannel: Channel[PrepOutcome]
prepChannel.open()

var prepThread: Thread[PrepArgs]
var prepStarted, prepInFlight: bool

proc prepProc(args: PrepArgs) {.thread.} =
  var outcome = PrepOutcome(lastRowid: args.afterRowid)
  try:
    let (rows, lastRowid) = readDaemonArticles(args.afterRowid, args.path)
    outcome.lastRowid = lastRowid
    outcome.headlines = newestFirst(rows)
    if args.keep > 0 and outcome.headlines.len > args.keep: outcome.headlines.setLen(args.keep)
    outcome.ok = true
  except CatchableError:
    discard   # ok = false: the caller keeps its position and tries again with the next event
  prepChannel.send(outcome)
  if args.notifyHwnd != 0:
    wakeUi(args.notifyHwnd, args.notifyMsg)

proc prepBusy*(): bool = prepInFlight

proc prepareDaemonAsync*(afterRowid: int64, path: string, keep: int, hwnd: int, msg: uint32): bool =
  ## False (nothing started) while the previous read is still running.
  if prepInFlight: return false
  if prepStarted: joinThread(prepThread)
  prepInFlight = true; prepStarted = true
  createThread(prepThread, prepProc, PrepArgs(afterRowid: afterRowid, path: path, keep: keep, notifyHwnd: hwnd, notifyMsg: msg))
  true

proc pollPrepared*(): tuple[ready: bool, outcome: PrepOutcome] =
  let received = prepChannel.tryRecv()
  if received.dataAvailable:
    prepInFlight = false
    (true, received.msg)
  else:
    (false, PrepOutcome())

# -- delayed wake-up ------------------------------------------------------------
# A chain of posted messages would starve the window's input (posted messages come before input and painting);
# with a pause between the slices, clicks and repaints get through.

type WakeArgs = object
  hwnd: int
  msg: uint32
  delayMs: int

var wakeThread: Thread[WakeArgs]
var wakeStarted: bool

proc wakeProc(args: WakeArgs) {.thread.} =
  sleep(args.delayMs)
  wakeUi(args.hwnd, args.msg)

proc wakeLater*(hwnd: int, msg: uint32, delayMs: int) =
  ## UI thread only; at most one pending wake-up (the previous one has fired by the time the UI asks again).
  if wakeStarted: joinThread(wakeThread)
  wakeStarted = true
  createThread(wakeThread, wakeProc, WakeArgs(hwnd: hwnd, msg: msg, delayMs: delayMs))
