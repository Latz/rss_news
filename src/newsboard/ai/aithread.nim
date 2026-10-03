## Runs one AI batch on a worker thread and posts a message to the UI when the
## outcome is in aiChannel (same pattern as fetcher.fetchAllAsync).

import ./aiservice
import ../config, ../model
from winim/lean import HWND, UINT, PostMessageW

type AiArgs = object
  ai: AiSettings
  items: seq[AiItem]
  categories: seq[string]
  clicks: ClickStats
  known: seq[AiItem]
  notifyHwnd: HWND
  notifyMsg: UINT

var aiChannel: Channel[AiOutcome]
aiChannel.open()

var aiThread: Thread[AiArgs]
var aiStarted, aiInFlight: bool

proc aiProc(args: AiArgs) {.thread.} =
  aiChannel.send(rateBatch(args.ai, args.items, args.categories, args.clicks, args.known))
  if args.notifyHwnd != 0:
    discard PostMessageW(args.notifyHwnd, args.notifyMsg, 0, 0)

proc aiBusy*(): bool = aiInFlight

proc rateAsync*(ai: AiSettings, items: seq[AiItem], categories: seq[string],
                clicks: ClickStats, known: seq[AiItem], hwnd: HWND, msg: UINT): bool =
  ## False (nothing started) while the previous batch is still running.
  if aiInFlight: return false
  if aiStarted: joinThread(aiThread)
  aiInFlight = true; aiStarted = true
  createThread(aiThread, aiProc, AiArgs(ai: ai, items: items, categories: categories, clicks: clicks, known: known,
                                        notifyHwnd: hwnd, notifyMsg: msg))
  true

proc pollAi*(): tuple[ready: bool, outcome: AiOutcome] =
  let r = aiChannel.tryRecv()
  if r.dataAvailable:
    aiInFlight = false
    (true, r.msg)
  else:
    (false, AiOutcome())
