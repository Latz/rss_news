## Runs one AI batch on a worker thread and posts a message to the UI when the
## outcome is in aiChannel (same pattern as fetcher.fetchAllAsync).

import ./aiservice, ./embeddings, ./topics
import ../config, ../model, ../i18n
from winim/lean import HWND, UINT, PostMessageW

type AiArgs = object
  ai: AiSettings
  items: seq[AiItem]
  categories: seq[string]
  clicks: ClickStats
  known: seq[AiItem]
  topics: TopicHints
  texts: PromptTexts          # the prompts in the interface language of the moment the batch was started
  notifyHwnd: HWND
  notifyMsg: UINT

var aiChannel: Channel[AiOutcome]
aiChannel.open()

var aiThread: Thread[AiArgs]
var aiStarted, aiInFlight: bool

proc aiProc(args: AiArgs) {.thread.} =
  aiChannel.send(rateBatch(args.ai, args.items, args.categories, args.texts, args.clicks, args.known, args.topics))
  if args.notifyHwnd != 0:
    discard PostMessageW(args.notifyHwnd, args.notifyMsg, 0, 0)

proc aiBusy*(): bool = aiInFlight

proc rateAsync*(ai: AiSettings, items: seq[AiItem], categories: seq[string],
                clicks: ClickStats, known: seq[AiItem], topics: TopicHints, hwnd: HWND, msg: UINT,
                texts: PromptTexts): bool =
  ## False (nothing started) while the previous batch is still running.
  if aiInFlight: return false
  if aiStarted: joinThread(aiThread)
  aiInFlight = true; aiStarted = true
  createThread(aiThread, aiProc, AiArgs(ai: ai, items: items, categories: categories, clicks: clicks, known: known, topics: topics,
                                        texts: texts, notifyHwnd: hwnd, notifyMsg: msg))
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

# -- topic distillation: a third small worker, same pattern -------------------

type TopicsArgs = object
  ai: AiSettings
  positive, negative: seq[string]
  current: TopicHints
  texts: PromptTexts
  notifyHwnd: HWND
  notifyMsg: UINT

var topicsChannel: Channel[TopicsOutcome]
topicsChannel.open()

var topicsThread: Thread[TopicsArgs]
var topicsStarted, topicsInFlight: bool

proc topicsProc(args: TopicsArgs) {.thread.} =
  topicsChannel.send(distillTopics(args.ai, args.positive, args.negative, args.current, args.texts))
  if args.notifyHwnd != 0:
    discard PostMessageW(args.notifyHwnd, args.notifyMsg, 0, 0)

proc topicsBusy*(): bool = topicsInFlight

proc topicsAsync*(ai: AiSettings, positive, negative: seq[string], current: TopicHints,
                  hwnd: HWND, msg: UINT, texts: PromptTexts): bool =
  if topicsInFlight: return false
  if topicsStarted: joinThread(topicsThread)
  topicsInFlight = true; topicsStarted = true
  createThread(topicsThread, topicsProc, TopicsArgs(ai: ai, positive: positive, negative: negative,
                                                    current: current, texts: texts, notifyHwnd: hwnd, notifyMsg: msg))
  true

proc pollTopics*(): tuple[ready: bool, outcome: TopicsOutcome] =
  let received = topicsChannel.tryRecv()
  if received.dataAvailable:
    topicsInFlight = false
    (true, received.msg)
  else:
    (false, TopicsOutcome())
