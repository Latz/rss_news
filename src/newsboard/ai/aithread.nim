## Runs one AI batch on a worker thread and posts a message to the UI when the
## outcome is in aiChannel (same pattern as fetcher.fetchAllAsync).

import ./aiservice, ./embeddings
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
  let received = aiChannel.tryRecv()
  if received.dataAvailable:
    aiInFlight = false
    (true, received.msg)
  else:
    (false, AiOutcome())

# -- embeddings: a second, independent worker so the AI batch and the embedding
# request never block each other's bookkeeping ------------------------------

type EmbedArgs = object
  ai: AiSettings
  texts: seq[string]
  notifyHwnd: HWND
  notifyMsg: UINT

var embedChannel: Channel[EmbedOutcome]
embedChannel.open()

var embedThread: Thread[EmbedArgs]
var embedStarted, embedInFlight: bool

proc embedProc(args: EmbedArgs) {.thread.} =
  embedChannel.send(embedBatch(args.ai, args.texts))
  if args.notifyHwnd != 0:
    discard PostMessageW(args.notifyHwnd, args.notifyMsg, 0, 0)

proc embedBusy*(): bool = embedInFlight

proc embedAsync*(ai: AiSettings, texts: seq[string], hwnd: HWND, msg: UINT): bool =
  if embedInFlight: return false
  if embedStarted: joinThread(embedThread)
  embedInFlight = true; embedStarted = true
  createThread(embedThread, embedProc, EmbedArgs(ai: ai, texts: texts, notifyHwnd: hwnd, notifyMsg: msg))
  true

proc pollEmbed*(): tuple[ready: bool, outcome: EmbedOutcome] =
  let received = embedChannel.tryRecv()
  if received.dataAvailable:
    embedInFlight = false
    (true, received.msg)
  else:
    (false, EmbedOutcome())
