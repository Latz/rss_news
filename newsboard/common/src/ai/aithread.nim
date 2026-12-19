## Runs one AI batch on a worker thread and posts a message to the UI when the
## outcome is in aiChannel (same pattern as fetcher.fetchAllAsync).

import ./aiservice, ./embeddings, ./topics
import ../config, ../model
import ../platform

type AiArgs = object
  ai: AiSettings
  items: seq[AiItem]
  categories: seq[string]
  clicks: ClickStats
  known: seq[AiItem]
  topics: TopicHints
  groupTitles: seq[string]    # not empty: a grouping request instead of a rating
  texts: PromptTexts          # the prompts in the interface language of the moment the batch was started
  notifyHwnd: int
  notifyMsg: uint32

var aiChannel: Channel[AiOutcome]
aiChannel.open()

var aiThread: Thread[AiArgs]
var aiStarted, aiInFlight: bool

proc aiProc(args: AiArgs) {.thread.} =
  aiChannel.send(if args.groupTitles.len > 0: groupBatch(args.ai, args.groupTitles)
                 else: rateBatch(args.ai, args.items, args.categories, args.texts, args.clicks, args.known, args.topics))
  if args.notifyHwnd != 0:
    wakeUi(args.notifyHwnd, args.notifyMsg)

proc aiBusy*(): bool = aiInFlight

proc rateAsync*(aiSettings: AiSettings, items: seq[AiItem], categories: seq[string],
                clicks: ClickStats, known: seq[AiItem], topics: TopicHints, hwnd: int, msg: uint32,
                texts: PromptTexts): bool =
  ## False (nothing started) while the previous batch is still running.
  if aiInFlight: return false
  if aiStarted: joinThread(aiThread)
  aiInFlight = true; aiStarted = true
  createThread(aiThread, aiProc, AiArgs(ai: aiSettings, items: items, categories: categories, clicks: clicks, known: known, topics: topics,
                                        texts: texts, notifyHwnd: hwnd, notifyMsg: msg))
  true

proc groupAsync*(aiSettings: AiSettings, titles: seq[string], hwnd: int, msg: uint32): bool =
  ## Shares the rating worker (and its message and channel): one AI request at a time.
  if aiInFlight or titles.len == 0: return false
  if aiStarted: joinThread(aiThread)
  aiInFlight = true; aiStarted = true
  createThread(aiThread, aiProc, AiArgs(ai: aiSettings, groupTitles: titles, notifyHwnd: hwnd, notifyMsg: msg))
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
  notifyHwnd: int
  notifyMsg: uint32

var embedChannel: Channel[EmbedOutcome]
embedChannel.open()

var embedThread: Thread[EmbedArgs]
var embedStarted, embedInFlight: bool

proc embedProc(args: EmbedArgs) {.thread.} =
  embedChannel.send(embedBatch(args.ai, args.texts))
  if args.notifyHwnd != 0:
    wakeUi(args.notifyHwnd, args.notifyMsg)

proc embedBusy*(): bool = embedInFlight

proc embedAsync*(aiSettings: AiSettings, texts: seq[string], hwnd: int, msg: uint32): bool =
  if embedInFlight: return false
  if embedStarted: joinThread(embedThread)
  embedInFlight = true; embedStarted = true
  createThread(embedThread, embedProc, EmbedArgs(ai: aiSettings, texts: texts, notifyHwnd: hwnd, notifyMsg: msg))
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
  notifyHwnd: int
  notifyMsg: uint32

var topicsChannel: Channel[TopicsOutcome]
topicsChannel.open()

var topicsThread: Thread[TopicsArgs]
var topicsStarted, topicsInFlight: bool

proc topicsProc(args: TopicsArgs) {.thread.} =
  topicsChannel.send(distillTopics(args.ai, args.positive, args.negative, args.current, args.texts))
  if args.notifyHwnd != 0:
    wakeUi(args.notifyHwnd, args.notifyMsg)

proc topicsBusy*(): bool = topicsInFlight

proc topicsAsync*(aiSettings: AiSettings, positive, negative: seq[string], current: TopicHints,
                  hwnd: int, msg: uint32, texts: PromptTexts): bool =
  if topicsInFlight: return false
  if topicsStarted: joinThread(topicsThread)
  topicsInFlight = true; topicsStarted = true
  createThread(topicsThread, topicsProc, TopicsArgs(ai: aiSettings, positive: positive, negative: negative,
                                                    current: current, texts: texts, notifyHwnd: hwnd, notifyMsg: msg))
  true

proc pollTopics*(): tuple[ready: bool, outcome: TopicsOutcome] =
  let received = topicsChannel.tryRecv()
  if received.dataAvailable:
    topicsInFlight = false
    (true, received.msg)
  else:
    (false, TopicsOutcome())
