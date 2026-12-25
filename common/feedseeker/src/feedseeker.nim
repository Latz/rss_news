## Feed discovery for a website: which RSS / Atom / JSON feeds it offers.
## A Nim port of feed-seeker's strategies (Z:\coding\feed-seeker), without its deep search (site crawling):
##   1. the address itself is a feed                       (fsSelf)
##   2. <link> elements of the page                         (fsMeta)
##   3. feed-like <a> links and URLs in the page text       (fsAnchor)
##   4. only when 1-3 found nothing: well-known feed paths below every path level of the site (fsBlind);
##      stops once an RSS and an Atom feed are found, or after 3 bot-protection pages in a row.
## Every candidate is fetched and checked with feedcore's parser. HTTP comes from feedcore/http, so the program
## picks WinHTTP or std/httpclient by its --path, as for feedcore.
##
##   let found = seekFeeds("heise.de")
##   for feed in found.feeds: echo feed.kind, " ", feed.url, " ", feed.title
import std/[strutils, sets, locks, algorithm]
import feedcore/http
import feedseeker/[candidates, probe]

export candidates.SeekMode, candidates.normalizeSite

type
  FeedSource* = enum fsSelf, fsMeta, fsAnchor, fsBlind
  FoundFeed* = object
    url*: string
    title*: string        ## the feed's own title ("" if it has none)
    linkTitle*: string    ## how the page names it (<link title> or link text), "" if not at all
    kind*: string         ## "rss", "atom" or "json"
    source*: FeedSource
  SeekOptions* = object
    timeoutSec*: int = 10          ## per request
    maxFeeds*: int = 0             ## 0 = no limit
    mode*: SeekMode = smStandard   ## how many paths blind search tries
    concurrency*: int = 4          ## parallel requests (1..10)
    blind*: bool = true            ## blind search when nothing else found a feed
    userAgent*: string = "FeedSeeker/0.1"
    proxy*: string
  SeekResult* = object
    site*: string                  ## the normalised address that was searched
    feeds*: seq[FoundFeed]
    error*: string                 ## the site could not be loaded at all
    challenged*: bool              ## a bot-protection page got in the way: there may be feeds after all
  SeekNotify* = proc (context: int) {.nimcall, gcsafe.}
    ## Called on the search thread when the result is waiting; must only wake the UI thread.

const ChallengeAbortRun = 3   ## blind search gives up after this many bot-protection pages in a row

# -- probing many URLs on a few threads ------------------------------------------------------

type
  SeekProgress = object
    done, total: int        ## probes finished / planned; atomic, read by the UI thread
  Pool = object
    lock: Lock
    urls: seq[string]
    next: int
    results: seq[tuple[index: int, probe: ProbeResult]]
    stop: bool
    challengeRun, challenges: int
    feedsWanted: int        ## stop after this many feeds, 0 = all
    feedsFound: int
    rssAndAtomStop, rssFound, atomFound: bool
    timeoutMs: int
    userAgent, proxy: string
    progress: ptr SeekProgress   ## nil = not counted

proc record(pool: ptr Pool, index: int, outcome: ProbeResult) =
  ## Keeps one result and decides whether the search goes on. Call with the lock held.
  pool.results.add (index, outcome)
  if outcome.challenged:
    inc pool.challengeRun
    inc pool.challenges
    if pool.challengeRun >= ChallengeAbortRun: pool.stop = true
  else:
    pool.challengeRun = 0
  if outcome.isFeed:
    inc pool.feedsFound
    if outcome.kind == "rss": pool.rssFound = true
    if outcome.kind == "atom": pool.atomFound = true
    if pool.feedsWanted > 0 and pool.feedsFound >= pool.feedsWanted: pool.stop = true
    if pool.rssAndAtomStop and pool.rssFound and pool.atomFound: pool.stop = true

proc worker(pool: ptr Pool) {.thread.} =
  var session: HttpSession = nil
  try: session = openSession(pool.userAgent, pool.proxy)
  except CatchableError: discard
  while true:
    var index = -1
    withLock pool.lock:
      if not pool.stop and pool.next < pool.urls.len:
        index = pool.next
        inc pool.next
    if index < 0: break
    let outcome = if session == nil: ProbeResult(error: "no HTTP session") else: probe(session, pool.urls[index], pool.timeoutMs)
    if pool.progress != nil: atomicInc pool.progress.done
    withLock pool.lock: pool.record(index, outcome)
  if session != nil: closeSession(session)

proc probeAll(urls: seq[string], opts: SeekOptions, feedsWanted: int, blindRules: bool, progress: ptr SeekProgress):
    tuple[results: seq[tuple[index: int, probe: ProbeResult]], challenges: int] =
  ## Probes `urls` on up to opts.concurrency threads; results in the order of `urls`.
  if urls.len == 0: return
  var pool = Pool(urls: urls, feedsWanted: feedsWanted, rssAndAtomStop: blindRules, timeoutMs: opts.timeoutSec * 1000,
                  userAgent: opts.userAgent, proxy: opts.proxy, progress: progress)
  initLock(pool.lock)
  let threadCount = min(clamp(opts.concurrency, 1, 10), urls.len)
  var threads = newSeq[Thread[ptr Pool]](threadCount)
  for i in 0 ..< threadCount: createThread(threads[i], worker, addr pool)
  joinThreads(threads)
  deinitLock(pool.lock)
  if not blindRules: pool.challenges = 0   # only blind search gives up on bot walls; meta/anchor misses are ordinary
  pool.results.sort(proc (a, b: tuple[index: int, probe: ProbeResult]): int = cmp(a.index, b.index))
  (pool.results, pool.challenges)

# -- the search ------------------------------------------------------------------------------

proc identity(url: string): string =
  ## Two spellings of one feed ("/rss" and "/rss/", http and https) count once.
  result = url.toLowerAscii()
  if result.startsWith("http://"): result = "https://" & result[7 .. ^1]
  while result.endsWith("/"): result.setLen(result.len - 1)

proc loadPage(site: var string, opts: SeekOptions, timeoutMs: int): ProbeResult =
  ## The page at `site`, tried on the other scheme too; `site` becomes the address that answered.
  var session: HttpSession = nil
  try:
    session = openSession(opts.userAgent, opts.proxy)
    result = probe(session, site, timeoutMs, keepBody = true)
    var otherScheme = ""
    if (result.status == 0 or result.status >= 400) and site.startsWith("http://"):
      otherScheme = "https://" & site[7 .. ^1]
    elif result.status == 0 and not result.challenged and site.startsWith("https://"):
      # no HTTPS at all (TLS refused, no certificate): some sites still answer on plain http; a 4xx would not change
      otherScheme = "http://" & site[8 .. ^1]
    if otherScheme.len > 0:
      let second = probe(session, otherScheme, timeoutMs, keepBody = true)
      if second.status in 200 .. 399:
        result = second
        site = otherScheme
  except CatchableError as err:
    result.error = err.msg.splitLines()[0]
  finally:
    if session != nil: closeSession(session)

proc loadError(page: ProbeResult): string =
  ## Why the start page gives nothing to search, "" when it answered.
  if page.status != 0 or page.challenged: ""
  elif page.error.len > 0: page.error
  else: "no answer"

proc untried(candidates: seq[Candidate], tried: var HashSet[string]): tuple[urls, titles: seq[string]] =
  for candidate in candidates:
    if not tried.containsOrIncl(identity(candidate.url)):
      result.urls.add candidate.url
      result.titles.add candidate.linkTitle

proc seek(site: string, opts: SeekOptions, progress: ptr SeekProgress): SeekResult =
  result.site = normalizeSite(site)
  if not isHttpUrl(result.site):
    result.error = "not a web address: " & site
    return
  let page = loadPage(result.site, opts, max(1, opts.timeoutSec) * 1000)
  if progress != nil: atomicInc progress.done
  result.error = loadError(page)
  if result.error.len > 0: return
  result.challenged = page.challenged
  let base = if page.permanentUrl.len > 0: page.permanentUrl else: result.site
  if page.isFeed:
    result.feeds.add FoundFeed(url: result.site, title: page.title, kind: page.kind, source: fsSelf)
    return

  var known = initHashSet[string]()      # identities of feeds found
  var tried = initHashSet[string]()      # URLs already probed
  tried.incl identity(result.site)
  proc full(found: seq[FoundFeed], opts: SeekOptions): bool = opts.maxFeeds > 0 and found.len >= opts.maxFeeds

  template run(candidates: seq[Candidate], origin: FeedSource, blindRules: bool) =
    let (urls, titles) = untried(candidates, tried)
    let wanted = if opts.maxFeeds > 0: opts.maxFeeds - result.feeds.len else: 0
    let (probed, challenges) = probeAll(urls, opts, wanted, blindRules, progress)
    if challenges >= ChallengeAbortRun: result.challenged = true
    for (index, outcome) in probed:
      if not outcome.isFeed or full(result.feeds, opts): continue
      let url = urls[index]
      let key = identity(url)
      if key in known or (outcome.permanentUrl.len > 0 and identity(outcome.permanentUrl) in known): continue
      known.incl key
      if outcome.permanentUrl.len > 0: known.incl identity(outcome.permanentUrl)
      result.feeds.add FoundFeed(url: url, title: outcome.title, linkTitle: titles[index], kind: outcome.kind,
                                 source: origin)

  let metas = metaCandidates(page.body, base)
  let anchors = anchorCandidates(page.body, base)
  var blind: seq[Candidate]
  if opts.blind:
    for url in blindCandidates(base, opts.mode): blind.add Candidate(url: url)
  # shortcut: the total counts candidates before de-duplication, so a search may end below 100 %; fine for a progress bar
  if progress != nil: atomicStoreN(addr progress.total, 1 + metas.len + anchors.len + blind.len, ATOMIC_RELAXED)
  run(metas, fsMeta, false)
  if not full(result.feeds, opts):
    run(anchors, fsAnchor, false)
  if result.feeds.len == 0 and opts.blind:
    run(blind, fsBlind, true)

proc seekFeeds*(site: string, opts = SeekOptions()): SeekResult =
  ## Blocking; safe on any thread; never raises.
  seek(site, opts, nil)

# -- one search in the background --------------------------------------------------------------

type SeekJob = object
  site: string
  opts: SeekOptions
  notify: SeekNotify
  context: int

var
  seekThread: Thread[SeekJob]
  seekChannel: Channel[SeekResult]
  seekRunning: bool
  channelOpen: bool
  seekProg: SeekProgress

proc seekMain(job: SeekJob) {.thread.} =
  seekChannel.send seek(job.site, job.opts, addr seekProg)
  if job.notify != nil: job.notify(job.context)

proc startSeek*(site: string, opts: SeekOptions, notify: SeekNotify = nil, context = 0): bool =
  ## Starts one search on a background thread; false while the previous one is not collected yet (pollSeek).
  if seekRunning: return false
  if not channelOpen:
    seekChannel.open()
    channelOpen = true
  seekRunning = true
  seekProg = SeekProgress()
  createThread(seekThread, seekMain, SeekJob(site: site, opts: opts, notify: notify, context: context))
  true

proc seekBusy*(): bool = seekRunning

proc seekProgress*(): tuple[done, total: int] =
  ## Of the running background search: probes finished and planned (total 0 until the page is loaded); 0/0 when idle.
  if not seekRunning: return
  (atomicLoadN(addr seekProg.done, ATOMIC_RELAXED), atomicLoadN(addr seekProg.total, ATOMIC_RELAXED))

proc pollSeek*(): tuple[ready: bool, result: SeekResult] =
  ## Non-blocking: ready once the search started with startSeek has finished.
  if not seekRunning: return
  let (got, value) = seekChannel.tryRecv()
  if not got: return
  joinThread(seekThread)
  seekRunning = false
  (true, value)
