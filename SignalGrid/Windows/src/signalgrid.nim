## SignalGrid - keyboard-first, ultra-dense RSS/Atom terminal.
## Win32 + Direct2D + DirectWrite, no GUI dependencies.
import std/[os, strutils, times, tables, sets, algorithm, locks, math, random, sequtils]
from std/unicode import runeLen, toLower, toUpper
import winim/lean
import feedlink
from feedbackend import FeedMode, DaemonSetting, FeedInfo, fmBuiltin, fmDaemon, dsAuto, dsNever, dsRemote
from feedsdb import DbArticle
import types, feedparse, http, d2d, analytics, daemonfeed, ai

# ---------------------------------------------------------------- constants
const
  MaxStories = 5000
  WmResults = WM_APP + 1
  WmFeedLink = WM_APP + 2
  WmDaemonTest = WM_APP + 3
  WmAiDone = WM_APP + 4
  WM_DPICHANGED = 0x02E0
  Workers = 4

type
  NavKind = enum nkAll, nkStar, nkCat, nkFeed
  NavItem = object
    kind: NavKind
    idx: int
    label: string
  Mode = enum mNormal, mSearch, mCmd
  SortCol = enum scNone, scAge, scSource, scCover, scAi, scTitle   ## list sorted by a column title (click or key)
  Job = object
    url, etag, lastMod: string
  FetchResult = object
    url: string
    ok, notModified: bool
    err, etag, lastMod: string
    items: seq[Story]
    ms: int

# ---------------------------------------------------------------- palette
let
  cBg = col(0x0d0e11)
  cPanel = col(0x101216)
  cBar = col(0x0a0b0d)
  cRow = col(0x14171c)
  cLine = col(0x1f232b)
  cText = col(0xc9d1d9)
  cBright = col(0xf0f6fc)
  cDim = col(0x6e7681)
  cDimmer = col(0x3d434c)
  cAccent = col(0x58a6ff)
  cStripe = col(0x14171c)        # every second list row, barely lighter than cPanel
  cHover = col(0x1d2735)         # list row under the mouse: clearly lighter than the stripes, calmer than the selection
  cSel = col(0x254a78)           # selected row, pane focused: clearly stronger than hover
  cSelDim = col(0x2a3441)        # selected row, pane not focused
  cHot = col(0xff7b3a)
  cGood = col(0x3fb950)
  cBad = col(0xf85149)
  cWarn = col(0xd29922)
  cStar = col(0xf2cc60)

# ---------------------------------------------------------------- state (UI thread only)
var
  hwnd: HWND
  feeds: seq[Feed]
  stories: seq[Story]
  seen: HashSet[uint64]
  view: seq[int32]
  nav: seq[NavItem]
  navSel, navTop, selPos, topPos = 0
  focus = 1                      # 0 = sources, 1 = stories
  mode = mNormal
  query, cmdBuf = ""
  unreadOnly, showHelp, sortHot = false
  cliMinAi = 0                   # `--min-ai N`: hide rated stories below N for this run (not saved to feeds.txt)
  sortCol = scNone               # column sort: scNone = by time / `w` (coverage or AI score)
  sortRev = false                # reverse of the column's first-click order
  showPreview = true
  timing = false
  timed = false
  frames = 0
  frameMsSum, frameMsMax, drawMsSum, presentMsSum = 0.0
  frameLog: seq[float]
  prof: array[5, float]
  watch: seq[string]
  interval = 600
  fontPref = "Cascadia Mono"
  fontPt = 13
  dpiScale = 1.0'f32
  count = 0                      # vim-style numeric prefix
  pendingG = false
  msg = ""
  gspark: array[48, uint16]
  relCache: seq[int]
  relFor: uint64
  dirtyCache = false
  lastMinute = -1
  noNet = false
  synthMode = false
  feedDaemonOff = false          # `@feeddaemon never` in feeds.txt: never look for the feeddaemon
  daemonRowid = 0'i64            # last feeds.db row taken over
  feedStatus = ""                # which way fetches, from the feedlink thread
  hoverRow = -1                  # list row (0 = first visible) under the mouse, -1 = none
  mouseTracked = false           # WM_MOUSELEAVE is requested
  pushedFeeds: HashSet[string]   # feeds.txt urls already subscribed at the daemon this run (no resending after a failure)
  droppedFeeds: HashSet[string]  # urls the last run subscribed at the daemon that feeds.txt no longer lists: to unsubscribe
  daemonUrl, daemonToken = ""    # `@feeddaemon remote <url> <token> [insecure]`: the external (Linux) daemon over HTTP
  daemonInsecure = false         # accept its untrusted / self-signed TLS certificate
  aiCfg = defaultAiCfg()         # `@ai ...` directives: AI rating of the headlines (ai.nim)
  aiTouched = false              # an @ai directive was read or set: saveConfig writes the block
  aiBusy = false                 # one rating request in flight
  aiKeys, aiKnownKeys: seq[uint64]   # story ids of the batch / context in flight
  aiRated = 0
  aiLastErr = ""
  aiPrompt, aiCached, aiCompl, aiReqs = 0   # tokens in / cached-in / out and requests of the current day (.ai-usage.txt)
  aiDay = ""
  cfgDir, cfgPath, cachePath: string
  # layout captured at paint time for mouse hit-testing
  lyNavX, lyNavW, lyCenX, lyCenW, lyY0, lyListY, lyH: float32
  lyNavRows, lyListRows: int

# ---------------------------------------------------------------- worker threads
var
  jobQ: seq[Job]
  resQ: seq[FetchResult]
  jobLock, resLock: Lock
  jobCond: Cond
  threads: array[Workers, Thread[int]]

proc nowUnix(): int64 = getTime().toUnix

const NL = chr(10)
var marks: string
proc mark(name: string) =
  ## startup profiling: ms since process creation (only used with --timing)
  var c, e, k, u: FILETIME
  GetProcessTimes(GetCurrentProcess(), addr c, addr e, addr k, addr u)
  var n: FILETIME
  GetSystemTimeAsFileTime(addr n)
  let t0 = (uint64(c.dwHighDateTime) shl 32) or uint64(c.dwLowDateTime)
  let t1 = (uint64(n.dwHighDateTime) shl 32) or uint64(n.dwLowDateTime)
  marks.add name & " " & $((t1 - t0) div 10000) & "ms" & NL

proc doFetch(job: Job): FetchResult =
  let t0 = epochTime()
  result.url = job.url
  let r = httpGet(job.url, job.etag, job.lastMod)
  result.etag = r.etag
  result.lastMod = r.lastMod
  if r.status == 304:
    result.ok = true
    result.notModified = true
  elif r.err.len > 0:
    result.err = r.err
  else:
    result.items = parseFeed(r.body, job.url, nowUnix())
    result.ok = result.items.len > 0
    if not result.ok: result.err = "no entries"
  result.ms = int((epochTime() - t0) * 1000)

proc workerMain(id: int) {.thread.} =
  {.cast(gcsafe).}:
    while true:
      acquire(jobLock)
      while jobQ.len == 0: wait(jobCond, jobLock)
      let job = jobQ[0]
      jobQ.delete(0)
      release(jobLock)
      let res = doFetch(job)
      acquire(resLock)
      resQ.add res
      release(resLock)
      PostMessage(hwnd, WmResults, 0, 0)

proc enqueue(fi: int) =
  if noNet or feeds[fi].status == fsLoading: return
  feeds[fi].status = fsLoading
  acquire(jobLock)
  jobQ.add Job(url: feeds[fi].url, etag: feeds[fi].etag, lastMod: feeds[fi].lastMod)
  release(jobLock)
  signal(jobCond)

# ---------------------------------------------------------------- helpers
proc invalidate() = InvalidateRect(hwnd, nil, 0)

proc hsl(h, s, l: float32): uint32 =
  proc f(n: float32): float32 =
    let k = (n + h / 30) mod 12
    let a = s * min(l, 1 - l)
    l - a * max(-1'f32, min(min(k - 3, 9 - k), 1'f32))
  (uint32(f(0) * 255) shl 16) or (uint32(f(8) * 255) shl 8) or uint32(f(4) * 255)

proc feedColor(name: string): uint32 =
  hsl(float32(fnv64(name) mod 360), 0.55, 0.68)

proc ageStr(s: int64): string =
  if s < 60: "now"
  elif s < 3600: $(s div 60) & "m"
  elif s < 86400: $(s div 3600) & "h"
  elif s < 86400 * 14: $(s div 86400) & "d"
  else: $(s div 86400 div 7) & "w"

proc heat(age: int64): Color =
  const stops = [(0'i64, 0xff5722'u32), (900'i64, 0xff9800'u32), (3600'i64, 0xffca28'u32),
                 (21600'i64, 0x9ccc65'u32), (86400'i64, 0x26a69a'u32), (259200'i64, 0x546e7a'u32)]
  if age >= stops[^1][0]: return col(stops[^1][1])
  for i in 1 ..< stops.len:
    if age < stops[i][0]:
      let t = float32(age - stops[i - 1][0]) / float32(stops[i][0] - stops[i - 1][0])
      return lerp(col(stops[i - 1][1]), col(stops[i][1]), t)
  col(stops[^1][1])

proc watchHit(title: string): string =
  if watch.len == 0: return
  let t = title.toLowerAscii
  for w in watch:
    if w in t: return w

proc cats(): seq[string] =
  for f in feeds:
    if f.cat notin result: result.add f.cat

proc hostOf(u: string): string =
  var s = u
  let p = s.find("://")
  if p >= 0: s = s[p + 3 .. ^1]
  let e = s.find({'/', '?', ':'})
  if e >= 0: s = s[0 ..< e]
  if s.startsWith("www."): s = s[4 .. ^1]
  s

proc feedByUrl(u: string): int =
  for i in 0 ..< feeds.len:
    if feeds[i].url == u: return i
  -1

proc shellExecW(h: HWND, op, file, params, dir: ptr uint16, show: int32): pointer {.stdcall, dynlib: "shell32", importc: "ShellExecuteW".}

proc openUrl(u: string) =
  if u.startsWith("http://") or u.startsWith("https://"):
    var op = toW("open")
    var f = toW(u)
    discard shellExecW(0, addr op[0], addr f[0], nil, nil, 1)

proc toClipboard(s: string) =
  var w = toW(s)
  if OpenClipboard(hwnd) == 0: return
  EmptyClipboard()
  let h = GlobalAlloc(GMEM_MOVEABLE, w.len * 2)
  if h != 0:
    let p = GlobalLock(h)
    copyMem(p, addr w[0], w.len * 2)
    GlobalUnlock(h)
    SetClipboardData(CF_UNICODETEXT, h)
  CloseClipboard()

# ---------------------------------------------------------------- persistence
proc saveConfig() =
  if synthMode: return
  var s = "# SignalGrid feeds:  CATEGORY | NAME | URL\n"
  s.add "@interval " & $interval & "\n@font " & fontPref & " " & $fontPt & "\n"
  if watch.len > 0: s.add "@watch " & watch.join(" ") & "\n"
  if feedDaemonOff: s.add "@feeddaemon never\n"
  elif daemonUrl.len > 0:
    s.add "@feeddaemon remote " & daemonUrl & " " & daemonToken & (if daemonInsecure: " insecure" else: "") & "\n"
  if aiTouched:
    s.add "@ai " & (if aiCfg.enabled: "on" else: "off") & "\n@aiapi " & aiCfg.api & "\n"
    if aiCfg.baseUrl.len > 0: s.add "@aiurl " & aiCfg.baseUrl & "\n"
    if aiCfg.model.len > 0: s.add "@aimodel " & aiCfg.model & "\n"
    if aiCfg.keyEnv.len > 0: s.add "@aikeyenv " & aiCfg.keyEnv & "\n"
    s.add "@aijson " & aiCfg.jsonMode & "\n@aimaxtokens " & $aiCfg.maxTokens & "\n"
    for (k, v) in aiCfg.headers: s.add "@aiheader " & k & ": " & v & "\n"
    s.add "@ailang " & aiCfg.lang & "\n@aitextlang " & (if aiCfg.textLang.len > 0: aiCfg.textLang else: "original") &
          "\n@aikeywords " & (if aiCfg.keywords: "on" else: "off") & "\n@aibatch " & $aiCfg.maxBatch & "\n@aiage " & $aiCfg.maxAgeHours & "\n"
    s.add "@aisnippet " & $aiCfg.snippetChars & "\n@aitimeout " & $aiCfg.timeoutSec & "\n@aiminscore " & $aiCfg.minScore & "\n"
    if aiCfg.apiKey.len > 0: s.add "@aikey " & aiCfg.apiKey & "\n"
    if aiCfg.interests.len > 0: s.add "@aiinterests " & aiCfg.interests.replace('\n', ' ') & "\n"
    for e in aiCfg.excluded: s.add "@ignore " & e & "\n"                 # one per line: a /regex/ may hold spaces
  for f in feeds: s.add f.cat & " | " & f.name & " | " & f.url & "\n"
  try: writeFile(cfgPath, s) except IOError: discard

proc pushedPath(): string = cfgDir / ".daemon-feeds.txt"

proc loadDroppedFeeds() =
  ## .daemon-feeds.txt = the feeds.txt urls of the last run that the daemon was in sync with; what is missing now was deleted by hand.
  droppedFeeds.clear()
  if not fileExists(pushedPath()): return
  var listed: HashSet[string]
  for f in feeds: listed.incl f.url
  for ln in readFile(pushedPath()).splitLines:
    let u = ln.strip
    if u.len > 0 and u notin listed: droppedFeeds.incl u

proc savePushedFeeds() =
  var s = ""
  for f in feeds: s.add f.url & "\n"
  try: writeFile(pushedPath(), s) except IOError: discard

proc loadConfig() =
  if not fileExists(cfgPath):
    # first start: the feed list is the `feeds.txt` shipped next to the exe (or in the project folder above build/)
    let dir = getAppDir()
    var seeded = false
    for src in [dir / "feeds.txt", dir.parentDir / "feeds.txt"]:
      if fileExists(src):
        try:
          copyFile(src, cfgPath)
          seeded = true
        except CatchableError: discard
        break
    if not seeded:
      writeFile(cfgPath, "# SignalGrid feeds:  CATEGORY | NAME | URL\n# Add feeds here or with :add <url> [CATEGORY] [name]\n@interval 600\n")
  feeds.setLen 0
  for raw in readFile(cfgPath).splitLines:
    let line = raw.strip
    if line.len == 0 or line[0] == '#': continue
    if line[0] == '@':
      let p = line.splitWhitespace
      case p[0]
      of "@interval":
        if p.len > 1:
          try: interval = clamp(parseInt(p[1]), 60, 86400)
          except ValueError: discard
      of "@watch": watch = p[1 .. ^1].mapIt(it.toLowerAscii)
      of "@feeddaemon":
        feedDaemonOff = p.len > 1 and p[1].toLowerAscii == "never"
        if p.len > 3 and p[1].toLowerAscii == "remote":
          daemonUrl = p[2]
          daemonToken = p[3]
          daemonInsecure = p.len > 4 and p[4].toLowerAscii == "insecure"
      of "@ai", "@aiurl", "@aimodel", "@aikey", "@ailang", "@aibatch", "@aiage", "@aisnippet", "@aitimeout",
         "@aiminscore", "@aiinterests", "@aiexclude", "@ignore", "@aitextlang", "@aikeywords", "@aiapi", "@aikeyenv", "@aijson", "@aimaxtokens", "@aiheader":
        aiTouched = true
        let arg = line[p[0].len .. ^1].strip
        proc num(lo, hi: int): int =
          try: clamp(parseInt(arg), lo, hi) except ValueError: -1
        case p[0]
        of "@ai": aiCfg.enabled = arg.toLowerAscii in ["on", "true", "1", "yes"]
        of "@aiurl": (if arg.len > 0: aiCfg.baseUrl = arg)
        of "@aimodel": (if arg.len > 0: aiCfg.model = arg)
        of "@aikey": aiCfg.apiKey = arg
        of "@ailang": (if arg.len > 0: aiCfg.lang = arg)
        of "@aitextlang": aiCfg.textLang = (if arg.toLowerAscii in ["original", "auto"]: "" else: arg)
        of "@aikeywords": aiCfg.keywords = arg.toLowerAscii in ["on", "true", "1", "yes"]
        of "@aibatch": (let v = num(1, 100); if v >= 0: aiCfg.maxBatch = v)
        of "@aiage": (let v = num(0, 720); if v >= 0: aiCfg.maxAgeHours = v)
        of "@aisnippet": (let v = num(0, 800); if v >= 0: aiCfg.snippetChars = v)
        of "@aitimeout": (let v = num(5, 300); if v >= 0: aiCfg.timeoutSec = v)
        of "@aiminscore": (let v = num(0, 10); if v >= 0: aiCfg.minScore = v)
        of "@aiinterests": aiCfg.interests = arg
        of "@aiapi": (if arg.toLowerAscii in ["openai", "anthropic"]: aiCfg.api = arg.toLowerAscii)
        of "@aikeyenv": aiCfg.keyEnv = arg
        of "@aijson": (if arg.toLowerAscii in ["schema", "object", "none"]: aiCfg.jsonMode = arg.toLowerAscii)
        of "@aimaxtokens": (let v = num(256, 64000); if v >= 0: aiCfg.maxTokens = v)
        of "@aiheader":
          let c = arg.find(':')            # `@aiheader Name: value`, may be repeated
          if c > 0: aiCfg.headers.add (arg[0 ..< c].strip, arg[c + 1 .. ^1].strip)
        of "@ignore": (if arg.len > 0: aiCfg.excluded.add (if isRegexEntry(arg): arg else: arg.toLower))
        else: aiCfg.excluded.add p[1 .. ^1].mapIt(it.toLower)   # @aiexclude: plain words
      of "@font":
        if p.len >= 3:
          fontPref = p[1 ..< p.len - 1].join(" ")
          try: fontPt = clamp(parseInt(p[^1]), 8, 40)
          except ValueError: discard
        elif p.len == 2: fontPref = p[1]
      else: discard
      continue
    let p = line.split('|')
    if p.len == 3 and p[2].strip.len > 0 and feeds.len < 64:
      feeds.add Feed(cat: p[0].strip.toUpperAscii, name: p[1].strip, url: p[2].strip,
                     color: feedColor(p[1].strip))

proc clean(s: string): string =
  result = s
  for c in result.mitems:
    if c in {'\t', '\n', '\r'}: c = ' '

proc saveCache() =
  if synthMode: return                 # benchmark data must never reach the real cache
  var s = newStringOfCap(stories.len * 300)
  for st in stories:
    if st.feed < 0 or st.feed >= feeds.len.int32: continue
    s.add st.id.toHex(16); s.add '\t'
    s.add feeds[st.feed].url; s.add '\t'
    s.add $st.t; s.add '\t'
    s.add (if st.read: "r" else: "") & (if st.star: "s" else: ""); s.add '\t'
    s.add clean(st.title); s.add '\t'
    s.add clean(st.link); s.add '\t'
    s.add clean(st.summary); s.add '\t'
    s.add formatFloat(st.score.float / 100, ffDecimal, 2); s.add '\t'      # AI score, two decimals
    s.add (if st.aiDone: "d" else: "") & (if st.timeless: "t" else: ""); s.add '\t'
    s.add $st.aiTries; s.add '\t'
    s.add $st.ctype; s.add '\t'
    s.add (if st.lead != 0: st.lead.toHex(16) else: ""); s.add '\t'
    s.add clean(st.cat); s.add '\t'
    s.add clean(st.aiSum); s.add '\t'
    s.add clean(st.hero); s.add '\t'
    s.add clean(st.kw); s.add '\n'
  try:
    writeFile(cachePath & ".tmp", s)
    moveFile(cachePath & ".tmp", cachePath)
  except CatchableError: discard
  dirtyCache = false

proc loadCache() =
  if not fileExists(cachePath): return
  var urls = initTable[string, int]()
  for i, f in feeds: urls[f.url] = i
  try:
    for line in lines(cachePath):
      let p = line.split('\t')
      if p.len < 6 or p[1] notin urls: continue
      var s: Story
      try:
        s.id = fromHex[uint64](p[0])
        s.t = parseBiggestInt(p[2])
      except ValueError: continue
      s.feed = int32(urls[p[1]])
      s.read = 'r' in p[3]
      s.star = 's' in p[3]
      s.title = p[4]
      s.link = p[5]
      if p.len > 6: s.summary = p[6]
      if p.len > 14:                   # AI columns (older caches stop at 7 columns)
        try:
          s.score = clamp(int(round(parseFloat(p[7]) * 100)), 0, 1000).uint16   # old caches hold whole numbers
          s.aiTries = clamp(parseInt(p[9]), 0, 255).uint8
          s.ctype = clamp(parseInt(p[10]), 0, ContentTypes.high).uint8
          if p[11].len > 0: s.lead = fromHex[uint64](p[11])
        except ValueError: discard
        s.aiDone = 'd' in p[8]
        s.timeless = 't' in p[8]
        s.cat = p[12]
        s.aiSum = p[13]
        s.hero = p[14]
        if p.len > 15: s.kw = p[15]
      if s.id in seen: continue
      seen.incl s.id
      stories.add s
  except IOError: discard

# ---------------------------------------------------------------- model
proc recompute() =
  let now = nowUnix()
  for f in feeds.mitems:
    f.unread = 0
    f.total = 0
    for v in f.spark.mitems: v = 0
  for v in gspark.mitems: v = 0
  for i in 0 ..< stories.len:
    let fi = stories[i].feed
    inc feeds[fi].total
    if not stories[i].read: inc feeds[fi].unread
    let h = (now - stories[i].t) div 3600
    if h < 24: inc feeds[fi].spark[23 - h]
    if h < 48: inc gspark[47 - h]
  recomputeCover(stories, now)

proc storyMatches(i: int, words: seq[string]): bool =
  let t = (stories[i].title & " " & feeds[stories[i].feed].name).toLowerAscii
  for w in words:
    if w notin t: return false
  true

proc currentId(): uint64 =
  ## 0 while the cursor rests on the first row, so the view keeps following the newest story.
  if selPos > 0 and selPos < view.len: stories[view[selPos]].id else: 0

proc aiActive(): bool = not noNet and not synthMode and aiAvailable(aiCfg)

proc rebuildView(keep: uint64 = 0) =
  view.setLen 0
  let tnow = nowUnix()
  let words = query.toLowerAscii.splitWhitespace
  let it = if nav.len > 0: nav[navSel] else: NavItem(kind: nkAll)
  let catName = if it.kind == nkCat: it.label else: ""
  for i in 0 ..< stories.len:
    let s = addr stories[i]
    case it.kind
    of nkStar: (if not s.star: continue)
    of nkCat: (if feeds[s.feed].cat != catName: continue)
    of nkFeed: (if s.feed != it.idx.int32: continue)
    of nkAll: discard
    if unreadOnly and s.read and not s.star: continue
    if words.len > 0 and not storyMatches(i, words): continue
    if aiCfg.excluded.len > 0 and isExcluded(s.title, aiCfg.excluded): continue   # ignore list works without the AI
    if aiCfg.enabled and hiddenByAi(s[], aiCfg, tnow): continue
    if cliMinAi > 0 and aiCfg.enabled and s.aiDone and effInt(s[], tnow) < cliMinAi: continue
    view.add int32(i)
  if sortCol != scNone:
    let col = if sortCol == scAi and not aiActive(): scCover else: sortCol
    var eff: seq[float]
    if col == scAi:
      eff = newSeq[float](stories.len)
      for v in view: eff[v] = effScore(stories[v], tnow)
    let rev = sortRev
    view.sort(proc(a, b: int32): int =
      var c = case col
        of scAge: cmp(stories[b].t, stories[a].t)            # youngest first
        of scSource: cmpIgnoreCase(feeds[stories[a].feed].name, feeds[stories[b].feed].name)
        of scCover: cmp(stories[b].cover, stories[a].cover)  # most sources first
        of scAi: cmp(eff[b], eff[a])                         # highest score first
        of scTitle: cmpIgnoreCase(stories[a].title, stories[b].title)
        else: 0
      if rev: c = -c
      if c != 0: c else: cmp(stories[b].t, stories[a].t))
  elif sortHot and aiActive():
    # AI score first (with the local freshness / coverage adjustments), then coverage, then time
    var eff = newSeq[float](stories.len)
    for v in view: eff[v] = effScore(stories[v], tnow)
    view.sort(proc(a, b: int32): int =
      if eff[a] != eff[b]: return cmp(eff[b], eff[a])
      let ca = stories[a].cover.int
      let cb = stories[b].cover.int
      if ca != cb: cmp(cb, ca) else: cmp(stories[b].t, stories[a].t))
  elif sortHot:
    view.sort(proc(a, b: int32): int =
      let ca = stories[a].cover.int
      let cb = stories[b].cover.int
      if ca != cb: cmp(cb, ca) else: cmp(stories[b].t, stories[a].t))
  selPos = 0
  if keep != 0:
    for i, v in view:
      if stories[v].id == keep:
        selPos = i
        break
  topPos = min(topPos, max(0, view.len - 1))

proc sortName(c: SortCol): string =
  case c
  of scAge: "age"
  of scSource: "source"
  of scCover: "coverage"
  of scAi: "AI score"
  of scTitle: "headline"
  of scNone: "time"

proc sortUp(c: SortCol, rev: bool): bool =
  ## true when the column reads ascending (arrow up): age, source and headline start ascending, coverage and AI descending
  (c in {scAge, scSource, scTitle}) != rev

proc sortBy(c: SortCol) =
  ## A column title was clicked / its key pressed: sort by it, the same column again reverses the order.
  if c == scNone: return
  if c == scAi and not aiActive():
    msg = "AI not active (:ai on)"
    return
  if sortCol == c: sortRev = not sortRev
  else:
    sortCol = c
    sortRev = false
  rebuildView(currentId())
  let up = sortUp(c, sortRev)
  msg = "sort: " & sortName(c) & " " & (case c
    of scAge: (if up: "newest first" else: "oldest first")
    of scSource, scTitle: (if up: "A-Z" else: "Z-A")
    else: (if up: "low to high" else: "high to low"))

proc headerCol(px: float32): SortCol =
  ## Column under x (pixels from the left edge of the stories pane); mirrors the layout of drawStories.
  let c = px / cw
  if c < 3: scNone
  elif c < 9: scAge
  elif c < 21: scSource
  elif c < 25: scCover
  elif aiActive() and c < 28: scAi
  else: scTitle

proc buildNav() =
  nav.setLen 0
  nav.add NavItem(kind: nkAll, label: "ALL")
  nav.add NavItem(kind: nkStar, label: "STARRED")
  for c in cats():
    nav.add NavItem(kind: nkCat, label: c)
    for i in 0 ..< feeds.len:
      if feeds[i].cat == c: nav.add NavItem(kind: nkFeed, idx: i, label: feeds[i].name)
  navSel = clamp(navSel, 0, nav.high)

proc sortAndCap() =
  stories.sort(proc(a, b: Story): int = cmp(b.t, a.t))
  if stories.len > MaxStories:
    var kept: seq[Story]
    var plain = 0
    for s in stories.mitems:
      if s.star or plain < MaxStories:
        if not s.star: inc plain
        kept.add move(s)
    stories = kept

proc scopeFeeds(): seq[int] =
  let it = nav[navSel]
  for i in 0 ..< feeds.len:
    case it.kind
    of nkCat: (if feeds[i].cat == it.label: result.add i)
    of nkFeed: (if i == it.idx: result.add i)
    else: result.add i

# ---------------------------------------------------------------- AI rating
type AiArgs = (AiCfg, seq[AiItem], seq[string], seq[AiItem], string)
var
  aiChan: Channel[AiOutcome]
  aiThread: Thread[AiArgs]
  aiStarted = false
aiChan.open()

proc aiMain(a: AiArgs) {.thread.} =
  {.cast(gcsafe).}:
    aiChan.send rateBatch(a[0], a[1], a[2], a[3], a[4])
    discard PostMessage(hwnd, WmAiDone, 0, 0)

proc aiCategories(): seq[string] =
  for s in stories:
    if s.cat.len > 0 and s.cat notin result: result.add s.cat

proc startAi(scanJunk = false) =
  ## Rates the stories that have no rating yet in one request (single flight). Nothing happens without a key.
  if aiBusy or not aiActive(): return
  let tnow = nowUnix()
  if scanJunk and markJunk(stories, aiCfg, tnow) > 0: dirtyCache = true
  let idx = pendingForAi(stories, aiCfg, tnow)
  if idx.len == 0: return
  var names: seq[string]
  for f in feeds: names.add f.name
  let items = toAiItems(stories, idx, names, tnow, aiCfg.snippetChars)
  let ctx = knownContext(stories, names, idx, idx, tnow)
  aiKeys = idx.mapIt(stories[it].id)
  aiKnownKeys = ctx.indices.mapIt(stories[it].id)
  aiBusy = true
  if aiStarted: joinThread(aiThread)
  aiStarted = true
  createThread(aiThread, aiMain,
               (aiCfg, items, aiCategories(), ctx.items, now().format("yyyy-MM-dd HH:mm dddd")))

proc aiToday(): string = now().format("yyyy-MM-dd")

proc loadAiUsage() =
  ## Today's counters survive a restart; an older day starts at zero.
  aiDay = aiToday()
  if synthMode: return
  try:
    let p = readFile(cfgDir / ".ai-usage.txt").strip.split('\t')
    if p.len == 5 and p[0] == aiDay:
      aiReqs = parseInt(p[1])
      aiPrompt = parseInt(p[2])
      aiCached = parseInt(p[3])
      aiCompl = parseInt(p[4])
  except CatchableError: discard

proc saveAiUsage() =
  if synthMode: return
  try:
    let f = cfgDir / ".ai-usage.txt"
    writeFile(f & ".tmp", [aiDay, $aiReqs, $aiPrompt, $aiCached, $aiCompl].join("\t"))
    moveFile(f & ".tmp", f)
  except CatchableError: discard

proc rollAiUsage() =
  let d = aiToday()
  if d != aiDay:
    aiDay = d
    aiReqs = 0
    aiPrompt = 0
    aiCached = 0
    aiCompl = 0

proc onAiDone() =
  let (got, o) = aiChan.tryRecv()
  if not got: return
  aiBusy = false
  var byId = initTable[uint64, int]()
  for i, s in stories: byId[s.id] = i          # the list may have been re-sorted while the request ran
  applyRatings(stories, aiKeys.mapIt(byId.getOrDefault(it, -1)), o, aiKnownKeys.mapIt(byId.getOrDefault(it, -1)))
  aiKeys.setLen 0
  aiKnownKeys.setLen 0
  dirtyCache = true
  if o.ok:
    aiRated += o.ratings.len
    aiLastErr = ""
    rollAiUsage()
    inc aiReqs
    aiPrompt += o.promptTokens
    aiCached += o.cachedTokens
    aiCompl += o.completionTokens
    saveAiUsage()
  else:
    aiLastErr = o.error
  recompute()                                  # coverage uses the new keywords
  rebuildView(currentId())
  invalidate()
  if o.ok: startAi()                           # more than one batch may be pending

proc aiStatus(): tuple[text: string, bad: bool] =
  ## Footer text: state, model and today's tokens in / out.
  let usage = "today " & usageLine(aiPrompt, aiCached, aiCompl)
  if noNet or synthMode: ("", false)
  elif not aiCfg.enabled: ("AI off", false)
  elif aiProblem(aiCfg).len > 0: (("AI: " & aiProblem(aiCfg) & " - local ranking"), true)
  elif aiLastErr.len > 0: (("AI error: " & aiLastErr).fit(50) & "  " & usage, true)
  elif aiBusy: ("AI rating...  " & usage, false)
  else: ("AI " & aiCfg.model.fit(24) & "  " & $aiRated & " rated  " & usage, false)

proc onResults() =
  var batch: seq[FetchResult]
  acquire(resLock)
  swap(batch, resQ)
  release(resLock)
  let now = nowUnix()
  var added = 0
  var failed = 0
  for r in batch.mitems:
    let fi = feedByUrl(r.url)
    if fi < 0: continue
    feeds[fi].ms = r.ms
    feeds[fi].lastFetch = now
    if r.ok:
      feeds[fi].status = fsOk
      feeds[fi].err = ""
      feeds[fi].nextFetch = now + interval
      if r.etag.len > 0: feeds[fi].etag = r.etag
      if r.lastMod.len > 0: feeds[fi].lastMod = r.lastMod
    else:
      feeds[fi].status = fsErr
      feeds[fi].err = r.err
      feeds[fi].nextFetch = now + min(interval, 180)
      inc failed
    for it in r.items.mitems:
      if it.id in seen: continue
      seen.incl it.id
      it.feed = int32(fi)
      stories.add move(it)
      inc added
  let keep = currentId()
  if added > 0:
    sortAndCap()
    dirtyCache = true
  recompute()
  startAi(added > 0)
  rebuildView(keep)
  SetTimer(hwnd, 3, 4000, nil)        # trim the working set once the fetch round has settled
  msg = if added > 0: "+" & $added & " new stories" else: "no new stories"
  if failed > 0: msg.add "  (" & $failed & " feed errors)"
  invalidate()

proc refreshAll(only: seq[int] = @[]) =
  if not linkBuiltinActive() and not noNet:
    linkRefresh()                      # daemon mode: the daemon fetches, the rows arrive as a link event
  elif only.len == 0:
    for i in 0 ..< feeds.len: enqueue i
  else:
    for i in only: enqueue i
  msg = "refreshing..."
  invalidate()

proc ingestRows(rows: seq[DbArticle]) =
  ## Daemon rows (from feeds.db, or pulled from the external daemon) become Stories.
  let now = nowUnix()
  var links = initHashSet[string]()
  for s in stories: links.incl s.link
  var added = 0
  for row in rows:
    let fi = feedByUrl(row.feedUrl)
    if fi < 0 or row.url.len == 0 or row.url in links: continue
    var s = toStory(row, int32(fi), now)
    if s.id in seen: continue
    seen.incl s.id
    links.incl s.link
    stories.add move(s)
    inc added
  let keep = currentId()
  if added > 0:
    sortAndCap()
    dirtyCache = true
  recompute()
  startAi(added > 0)
  rebuildView(keep)
  if added > 0: msg = "+" & $added & " new stories"

proc takeDaemonRows() =
  ## New rows of the local daemon's feeds.db.
  let (rows, last) = readDaemonRows(daemonRowid, cfgDir / "feeds.db")
  daemonRowid = last
  ingestRows(rows)

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new rows from the daemon, feed-list changes, feed info.
  while true:
    let (ok, ev) = linkPoll()
    if not ok: break
    feedStatus = ev.status
    if ev.feedsChanged and adoptDaemonFeeds(feeds, ev.feeds, feedColor, droppedFeeds):
      buildNav()
      saveConfig()
    if ev.modeChanged and ev.mode == fmBuiltin: refreshAll()   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if daemonUrl.len > 0 and not feedDaemonOff:
      # external daemon: the pulled articles come with the event, there is no local feeds.db
      if ev.newData:
        ingestRows(ev.articles)
        saveCache()
        linkAck(ev.upTo)
        linkRequestInfo()
    elif ev.newData or (ev.modeChanged and ev.mode == fmDaemon):
      takeDaemonRows()
      if ev.newData:
        saveCache()
        linkAck(ev.upTo)               # the stories are in memory and saved: acknowledge exactly that far
      linkRequestInfo()
    if ev.infoValid:
      let now = nowUnix()
      for i in ev.info:
        let fi = feedByUrl(i.url)
        if fi >= 0: feeds[fi].applyInfo(i, now)
      if ev.mode == fmDaemon and not noNet:
        # feeds.txt is only handed over once (empty daemon): subscribe what the daemon lacks, e.g. feeds added by editing the file
        var held: HashSet[string]
        for i in ev.info: held.incl i.url
        var sent = false
        for f in feeds:
          if f.url notin held and f.url notin pushedFeeds:
            pushedFeeds.incl f.url
            linkAddFeed(f.url, f.name)
            sent = true
        if ev.info.len > 0:                      # an empty answer may be a failed query: decide nothing then
          for u in droppedFeeds:
            if u in held: linkRemoveFeed(u)      # deleted from feeds.txt by hand: unsubscribe at the daemon too
          if droppedFeeds.len > 0: sent = true
          droppedFeeds.clear()
          savePushedFeeds()
        if sent: linkRequestInfo()
  invalidate()

proc markRead(i: int, v: bool) =
  if stories[i].read == v: return
  stories[i].read = v
  let f = stories[i].feed
  feeds[f].unread += (if v: -1 else: 1)
  dirtyCache = true

proc deleteFeed(fi: int) =
  if not noNet: linkRemoveFeed(feeds[fi].url)
  var kept: seq[Story]
  for s in stories.mitems:
    if s.feed == fi.int32: continue
    if s.feed > fi.int32: dec s.feed
    kept.add move(s)
  stories = kept
  feeds.delete(fi)
  buildNav()
  recompute()
  rebuildView()
  saveConfig()
  dirtyCache = true

var
  testChan: Channel[string]
  testThread: Thread[(string, string, bool)]
testChan.open()

proc testMain(a: (string, string, bool)) {.thread.} =
  let r = checkRemote(a[0], a[1], a[2])
  testChan.send(if r.len == 0: "external daemon: connection ok" else: "external daemon: " & r)
  PostMessage(hwnd, WmDaemonTest, 0, 0)

proc daemonCmd(p: seq[string]) =
  let sub = if p.len > 1: p[1].toLowerAscii else: ""
  case sub
  of "remote":
    if p.len < 4 or not p[2].startsWith("http"):
      msg = "usage: :daemon remote <http(s)://host:port> <token> [insecure]"
      return
    daemonUrl = p[2]
    daemonToken = p[3]
    daemonInsecure = p.len > 4 and p[4].toLowerAscii == "insecure"
    feedDaemonOff = false
    saveConfig()
    msg = "external daemon saved - restart SignalGrid to use it (:daemon test checks it now)"
  of "local", "auto":
    daemonUrl = ""
    daemonToken = ""
    feedDaemonOff = false
    saveConfig()
    msg = "local daemon (auto) - restart SignalGrid to apply"
  of "never", "off":
    daemonUrl = ""
    daemonToken = ""
    feedDaemonOff = true
    saveConfig()
    msg = "daemon off, own fetching only - restart SignalGrid to apply"
  of "test":
    if daemonUrl.len == 0:
      msg = "no external daemon configured (:daemon remote <url> <token> [insecure])"
      return
    createThread(testThread, testMain, (daemonUrl, daemonToken, daemonInsecure))
    msg = "testing external daemon..."
  else:
    msg = "usage: :daemon remote <url> <token> [insecure] | local | never | test"

proc aiCmd(p: seq[string]) =
  let sub = if p.len > 1: p[1].toLowerAscii else: ""
  case sub
  of "on", "off":
    aiCfg.enabled = sub == "on"
    aiTouched = true
    saveConfig()
    for s in stories.mitems:
      if not s.aiDone: s.aiTries = 0
    rebuildView(currentId())
    if aiCfg.enabled and aiProblem(aiCfg).len > 0:
      msg = "AI on, but " & aiProblem(aiCfg) & ": set @aiurl / @aimodel / @aikey (or @aikeyenv) in feeds.txt"
    else:
      msg = "AI " & sub
      startAi(true)
  of "key":
    if p.len < 3:
      msg = "usage: :ai key <api key>"
      return
    aiCfg.apiKey = p[2]
    aiTouched = true
    saveConfig()
    for s in stories.mitems:
      if not s.aiDone: s.aiTries = 0
    aiLastErr = ""
    msg = "AI key saved (stored in feeds.txt)"
    startAi(true)
  of "model":
    if p.len < 3:
      msg = "model: " & aiCfg.model
      return
    aiCfg.model = p[2]
    aiTouched = true
    saveConfig()
    msg = "AI model " & aiCfg.model
  of "url":
    if p.len < 3:
      msg = "url: " & aiCfg.baseUrl
      return
    aiCfg.baseUrl = p[2]
    aiTouched = true
    saveConfig()
    msg = "AI url " & aiCfg.baseUrl
  of "api":
    if p.len < 3 or p[2].toLowerAscii notin ["openai", "anthropic"]:
      msg = "api: " & aiCfg.api & "   usage: :ai api openai|anthropic"
      return
    aiCfg.api = p[2].toLowerAscii
    aiTouched = true
    saveConfig()
    msg = "AI api style " & aiCfg.api
  of "min":
    let cur = max(aiCfg.minScore, cliMinAi)
    if p.len < 3:
      msg = "min AI score: " & (if cur > 0: $cur else: "off") & "   usage: :ai min 0-10"
      return
    try:
      aiCfg.minScore = clamp(parseInt(p[2]), 0, 10)
    except ValueError:
      msg = "usage: :ai min 0-10"
      return
    cliMinAi = 0                       # the command replaces a `--min-ai` start option
    aiTouched = true
    saveConfig()
    rebuildView(currentId())
    msg = "min AI score " & (if aiCfg.minScore > 0: $aiCfg.minScore else: "off")
  of "rerate":
    if not aiActive():
      msg = "AI is not active (:ai on, :ai key <key>)"
      return
    let tnow = nowUnix()
    var n = 0
    for s in stories.mitems:
      if n >= aiCfg.maxBatch: break
      if eligibleForAi(s, aiCfg, tnow):
        s.aiDone = false
        s.aiTries = 0
        s.lead = 0
        inc n
    dirtyCache = true
    msg = "re-rating " & $n & " stories"
    startAi(true)
  of "status", "":
    msg = "AI " & (if aiCfg.enabled: "on" else: "off") & "  " & aiCfg.api & " " & aiCfg.model & " @ " & aiCfg.baseUrl &
          (if aiProblem(aiCfg).len > 0: "  (" & aiProblem(aiCfg) & ")" else: "")
  else: msg = "usage: :ai on|off | key <k> | model <m> | url <u> | api openai|anthropic | min 0-10 | rerate | status"

proc runCmd(line: string) =
  let p = line.strip.splitWhitespace
  if p.len == 0: return
  case p[0]
  of "q", "quit", "exit": DestroyWindow(hwnd)
  of "r", "refresh": refreshAll()
  of "add":
    if p.len < 2 or not p[1].startsWith("http"):
      msg = "usage: :add <url> [category] [name...]"
      return
    if feedByUrl(p[1]) >= 0:
      msg = "feed already present"
      return
    if feeds.len >= 64:
      msg = "feed limit (64) reached"
      return
    let cat = if p.len > 2: p[2].toUpperAscii else: "MISC"
    let name = if p.len > 3: p[3 .. ^1].join(" ") else: hostOf(p[1])
    feeds.add Feed(cat: cat, name: name, url: p[1], color: feedColor(name))
    buildNav()
    saveConfig()
    if linkBuiltinActive() or noNet: enqueue(feeds.high)
    if not noNet: linkAddFeed(p[1], name)
    msg = "added " & name
  of "del":
    if nav[navSel].kind == nkFeed:
      let n = feeds[nav[navSel].idx].name
      deleteFeed(nav[navSel].idx)
      msg = "removed " & n
    else: msg = "select a feed in the sources pane first"
  of "daemon": daemonCmd(p)
  of "ignore", "unignore":
    if p.len < 2:
      msg = "ignored words: " & (if aiCfg.excluded.len > 0: aiCfg.excluded.join(" ") else: "none") &
            "   usage: :ignore <word...> | :unignore <word...>"
      return
    let rest = line.strip[p[0].len .. ^1].strip
    var entries: seq[string]
    if rest.startsWith("/"): entries = @[rest]          # a /regex/ is one entry, spaces included
    else: entries = p[1 .. ^1].mapIt(it.toLower)
    for t in entries:
      if p[0] == "ignore":
        let bad = validIgnore(t)
        if bad.len > 0:
          msg = "bad regex: " & bad
          return
        if t notin aiCfg.excluded: aiCfg.excluded.add t
      else:
        aiCfg.excluded.keepItIf(it != t)
    aiTouched = true
    saveConfig()
    rebuildView(currentId())
    msg = "ignored words: " & (if aiCfg.excluded.len > 0: aiCfg.excluded.join(" ") else: "none")
  of "ai": aiCmd(p)
  of "watch":
    watch = p[1 .. ^1].mapIt(it.toLowerAscii)
    saveConfig()
    msg = "watching: " & watch.join(" ")
  of "font":
    if p.len > 1:
      try:
        fontPt = clamp(parseInt(p[^1]), 8, 40)
        if p.len > 2: fontPref = p[1 ..< p.len - 1].join(" ")
        gfxFont(fontPref, float32(fontPt) * dpiScale)
        saveConfig()
      except ValueError: msg = "usage: :font [name] <size>"
  of "sort":
    let arg = if p.len > 1: p[1].toLowerAscii else: ""
    let col = case arg
      of "age": scAge
      of "source", "feed": scSource
      of "cover", "coverage": scCover
      of "ai", "score": scAi
      of "title", "headline": scTitle
      else: scNone
    if col != scNone: sortBy(col)
    else:
      sortCol = scNone
      sortRev = false
      sortHot = arg == "hot"
      rebuildView(currentId())
      msg = "sort: " & (if sortHot: (if aiActive(): "AI score" else: "coverage") else: "time")
  of "interval":
    if p.len > 1:
      try:
        interval = clamp(parseInt(p[1]), 60, 86400)
        saveConfig()
        msg = "interval " & $interval & "s"
      except ValueError: discard
  of "read":
    for i in 0 ..< stories.len: stories[i].read = true
    recompute()
    rebuildView(currentId())
    dirtyCache = true
    msg = "all marked read"
  of "help": showHelp = true
  else: msg = "unknown command: " & p[0]

# ---------------------------------------------------------------- navigation
proc listRows(): int = max(1, lyListRows)

proc ensureVisible() =
  let rows = listRows()
  let so = min(2, rows div 4)
  if selPos < topPos + so: topPos = max(0, selPos - so)
  if selPos > topPos + rows - 1 - so: topPos = max(0, selPos - rows + 1 + so)

proc ensureNavVisible() =
  let rows = max(1, lyNavRows)
  if navSel < navTop: navTop = navSel
  if navSel >= navTop + rows: navTop = navSel - rows + 1

proc moveSel(d: int) =
  if focus == 0:
    let n = clamp(navSel + d, 0, nav.high)
    if n != navSel:
      navSel = n
      ensureNavVisible()
      rebuildView()
      topPos = 0
  elif view.len > 0:
    selPos = clamp(selPos + d, 0, view.high)
    ensureVisible()

proc gotoSel(p: int) =
  if focus == 0:
    moveSel(p - navSel)
  elif view.len > 0:
    selPos = clamp(p, 0, view.high)
    ensureVisible()

proc nextUnread(dir: int) =
  var i = selPos + dir
  while i >= 0 and i < view.len:
    if not stories[view[i]].read:
      selPos = i
      ensureVisible()
      return
    i += dir
  msg = "no more unread"

proc openSel() =
  if selPos < view.len:
    let i = view[selPos]
    openUrl(stories[i].link)
    markRead(i, true)

# ---------------------------------------------------------------- input
proc normalChar(ch: int) =
  let c = chr(ch and 0x7F)
  let had = count
  let n = max(1, count)
  if ch < 128 and c in {'0' .. '9'} and not (c == '0' and count == 0):
    count = count * 10 + (ord(c) - ord('0'))
    return
  count = 0
  if c != 'g': pendingG = false
  msg = ""
  case c
  of 'j': moveSel(n)
  of 'k': moveSel(-n)
  of 'g':
    if pendingG:
      gotoSel(0)
      pendingG = false
    else: pendingG = true
  of 'G': gotoSel(if had > 0: had - 1 else: (if focus == 0: nav.high else: view.high))
  of 'h': focus = 0
  of 'l':
    focus = 1
  of 'o': openSel()
  of 'm':
    if selPos < view.len:
      let i = view[selPos]
      markRead(i, not stories[i].read)
  of 'M':
    for v in view: markRead(v, true)
    msg = "marked " & $view.len & " read"
  of 'u':
    unreadOnly = not unreadOnly
    rebuildView(currentId())
  of 's':
    if selPos < view.len:
      let i = view[selPos]
      stories[i].star = not stories[i].star
      dirtyCache = true
  of 'S':
    navSel = (if nav[navSel].kind == nkStar: 0 else: 1)
    ensureNavVisible()
    rebuildView()
  of '/':
    mode = mSearch
  of ':':
    mode = mCmd
    cmdBuf = ""
  of 'r': refreshAll()
  of 'R': refreshAll(scopeFeeds())
  of 'n': nextUnread(1)
  of 'N': nextUnread(-1)
  of 'p': showPreview = not showPreview
  of 'w':
    sortCol = scNone
    sortRev = false
    sortHot = not sortHot
    rebuildView(currentId())
    msg = "sort: " & (if sortHot: (if aiActive(): "AI score" else: "coverage") else: "time")
  of 'a': sortBy(scAge)
  of 'f': sortBy(scSource)
  of 'x': sortBy(scCover)
  of 'i': sortBy(scAi)
  of 't': sortBy(scTitle)
  of 'y':
    if selPos < view.len:
      toClipboard(stories[view[selPos]].link)
      msg = "link copied"
  of '?': showHelp = true
  of '+', '=':
    fontPt = min(40, fontPt + 1)
    gfxFont(fontPref, float32(fontPt) * dpiScale)
  of '-':
    fontPt = max(8, fontPt - 1)
    gfxFont(fontPref, float32(fontPt) * dpiScale)
  else: discard
  invalidate()

proc pushUtf8(s: var string, ch: int) =
  if ch < 0x80: s.add char(ch)
  elif ch < 0x800:
    s.add char(0xC0 or (ch shr 6)); s.add char(0x80 or (ch and 0x3F))
  else:
    s.add char(0xE0 or (ch shr 12)); s.add char(0x80 or ((ch shr 6) and 0x3F)); s.add char(0x80 or (ch and 0x3F))

proc popUtf8(s: var string) =
  while s.len > 0:
    let b = s[^1].ord
    s.setLen(s.len - 1)
    if (b and 0xC0) != 0x80: break

proc inputChar(ch: int) =
  let target = if mode == mSearch: addr query else: addr cmdBuf
  case ch
  of 27:
    if mode == mSearch:
      query = ""
      rebuildView()
    mode = mNormal
  of 13:
    let m = mode
    mode = mNormal
    if m == mCmd:
      let line = cmdBuf
      cmdBuf = ""
      runCmd(line)
  of 8:
    if target[].len == 0:
      mode = mNormal
    else:
      popUtf8(target[])
      if mode == mSearch: rebuildView()
  else:
    if ch >= 32:
      pushUtf8(target[], ch)
      if mode == mSearch: rebuildView()
  invalidate()

proc ctrlDown(): bool = (GetKeyState(VK_CONTROL) and 0x8000) != 0
proc shiftDown(): bool = (GetKeyState(VK_SHIFT) and 0x8000) != 0

proc onKeyDown(vk: int): bool =
  ## returns true when handled
  if showHelp:
    showHelp = false
    invalidate()
    return true
  if mode != mNormal:
    return vk in {VK_UP.int, VK_DOWN.int}
  let half = max(1, (if focus == 1: listRows() else: lyNavRows) div 2)
  case vk
  of VK_DOWN.int: moveSel(max(1, count))
  of VK_UP.int: moveSel(-max(1, count))
  of VK_NEXT.int: moveSel(listRows() - 1)
  of VK_PRIOR.int: moveSel(-(listRows() - 1))
  of VK_HOME.int: gotoSel(0)
  of VK_END.int: gotoSel(if focus == 0: nav.high else: view.high)
  of VK_RETURN.int:
    if focus == 0: focus = 1 else: openSel()
  of VK_ESCAPE.int:
    if query.len > 0:
      query = ""
      rebuildView(currentId())
    elif unreadOnly:
      unreadOnly = false
      rebuildView(currentId())
    else: focus = 1
  of VK_TAB.int: focus = 1 - focus
  of VK_F1.int: showHelp = true
  of VK_LEFT.int: focus = 0
  of VK_RIGHT.int: focus = 1
  of VK_SPACE.int:
    if selPos < view.len:
      let i = view[selPos]
      markRead(i, not stories[i].read)
  of 'D'.ord:
    if not ctrlDown(): return false
    moveSel(half)
  of 'U'.ord:
    if not ctrlDown(): return false
    moveSel(-half)
  of 'F'.ord:
    if not ctrlDown(): return false
    mode = mSearch
  of 'L'.ord:
    if not ctrlDown(): return false
    refreshAll()
  else: return false
  count = 0
  invalidate()
  true

# ---------------------------------------------------------------- rendering
proc panelTitle(x, y, w: float32, title: string, focused: bool) =
  fillRect(x, y, w, rh, cRow)
  text(x + cw, y, title, if focused: cAccent else: cDim, true)
  hline(x, y + rh - 1, w, if focused: cAccent else: cLine)

proc sparkBars(x, y, w, h: float32, vals: openArray[uint16], c: Color) =
  var mx = 1'u16
  for v in vals: mx = max(mx, v)
  let bw = w / vals.len.float32
  for i, v in vals:
    let bh = if v == 0: 1'f32 else: max(2'f32, h * v.float32 / mx.float32)
    fillRect(x + i.float32 * bw, y + h - bh, max(1'f32, bw - 1), bh, if v == 0: cDimmer else: c)

proc drawHeader(w: float32) =
  fillRect(0, 0, w, rh, cBar)
  text(cw, 0, "SIGNALGRID", cAccent, true)
  let t = now()
  text(cw * 12, 0, t.format("HH:mm"), cDim)
  text(cw * 19, 0, "48h", cDim)
  sparkBars(cw * 23, 3, cw * 24, rh - 6, gspark, cHot)
  var unread, ok, bad, load = 0
  for f in feeds:
    unread += f.unread
    case f.status
    of fsOk: inc ok
    of fsErr: inc bad
    of fsLoading: inc load
    else: discard
  var x = cw * 49
  text(x, 0, "STORIES", cDim); text(x + cw * 8, 0, $stories.len, cText, true)
  x += cw * 8 + float32(($stories.len).len + 2) * cw
  text(x, 0, "UNREAD", cDim); text(x + cw * 7, 0, $unread, cAccent, true)
  x += cw * 7 + float32(($unread).len + 2) * cw
  text(x, 0, "FEEDS", cDim)
  text(x + cw * 6, 0, $ok & "/" & $feeds.len, cGood, true)
  if bad > 0: text(x + cw * 6 + float32(($ok & "/" & $feeds.len).len + 1) * cw, 0, $bad & " err", cBad, true)
  if load > 0: textR(w - cw, 0, "fetching " & $load, cWarn, true)
  elif feedStatus.len > 0: textR(w - cw, 0, feedStatus, cDim)   # which way fetches: daemon or own
  hline(0, rh - 1, w, cLine)

proc drawNav(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cPanel)
  panelTitle(x, y0, w, "SOURCES", focus == 0)
  lyNavRows = int((h - rh) / rh)
  ensureNavVisible()
  let cols = int(w / cw)
  for r in 0 ..< lyNavRows:
    let i = navTop + r
    if i >= nav.len: break
    let y = y0 + rh * float32(r + 1)
    let it = nav[i]
    if i == navSel:
      fillRect(x, y, w, rh, if focus == 0: cSel else: cSelDim)
      fillRect(x, y, 2, rh, cAccent)
    case it.kind
    of nkAll:
      var u = 0
      for f in feeds: u += f.unread
      text(x + cw, y, "ALL", cText, true)
      if u > 0: textR(x + w - cw, y, $u, cAccent, true)
    of nkStar:
      var n = 0
      for s in stories:
        if s.star: inc n
      text(x + cw, y, "★ STARRED", cStar, true)
      if n > 0: textR(x + w - cw, y, $n, cStar)
    of nkCat:
      var u = 0
      for f in feeds:
        if f.cat == it.label: u += f.unread
      text(x + cw, y, it.label, cDim, true)
      hline(x + cw * float32(it.label.len + 2), y + rh / 2, w - cw * float32(it.label.len + 2) - cw * 6, cLine)
      if u > 0: textR(x + w - cw, y, $u, cText)
    of nkFeed:
      let f = addr feeds[it.idx]
      let sc = case f.status
        of fsOk: cGood
        of fsErr: cBad
        of fsLoading: cWarn
        else: cDimmer
      dot(x + cw * 1.5, y + rh / 2, 3, sc)
      let nameCols = max(4, cols - 3 - 4 - 9)
      text(x + cw * 3, y, it.label.fit(nameCols), if f.unread > 0: cText else: cDim)
      if f.unread > 0: textR(x + w - cw * 9.5, y, $f.unread, cAccent, true)
      sparkBars(x + w - cw * 9, y + 3, cw * 8, rh - 6, f.spark, col(f.color))

proc drawStories(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cBg)
  panelTitle(x, y0, w, "STORIES", focus == 1)
  var info = nav[navSel].label
  let ac = if sortCol == scAi and not aiActive(): scCover else: sortCol   # AI column hidden: sorted by coverage
  if unreadOnly: info.add "  [unread]"
  if sortCol != scNone: info.add "  [by " & sortName(ac) & "]"
  elif sortHot: info.add (if aiActive(): "  [score]" else: "  [coverage]")
  if query.len > 0: info.add "  /" & query
  text(x + cw * 10, y0, info, cDim)
  textR(x + w - cw, y0, (if view.len == 0: "0" else: $(selPos + 1)) & "/" & $view.len, cDim)
  let hy = y0 + rh
  fillRect(x, hy, w, rh, cPanel)
  let cols = int(w / cw)
  let aiOn = aiActive()
  proc colTitle(cx: float32, c: SortCol, label: string) =
    ## column title; the active sort column is highlighted with an arrow (up = ascending)
    let act = ac == c
    text(x + cw * cx, hy, label, if act: cAccent else: cDimmer, true)
    if act: text(x + cw * (cx + label.runeLen.float32), hy, if sortUp(sortCol, sortRev): "▲" else: "▼", cAccent, true)
  colTitle(3, scAge, "AGE")
  colTitle(9, scSource, "SOURCE")
  colTitle(21, scCover, "×")
  if aiOn: colTitle(25, scAi, "AI")
  let hx = if aiOn: 28 else: 25      # headline column
  colTitle(hx.float32, scTitle, "HEADLINE")
  lyListY = hy + rh
  lyListRows = int((y0 + h - lyListY) / rh)
  ensureVisible()
  let now = nowUnix()
  for r in 0 ..< lyListRows:
    let p = topPos + r
    if p >= view.len: break
    let st = addr stories[view[p]]
    let y = lyListY + rh * float32(r)
    if p == selPos:
      fillRect(x, y, w, rh, if focus == 1: cSel else: cSelDim)
      fillRect(x, y, 4, rh, cAccent)
      if focus == 1:
        hline(x, y, w, cAccent.withA(0.5))
        hline(x, y + rh - 1, w, cAccent.withA(0.5))
    elif r == hoverRow:
      fillRect(x, y, w, rh, cHover)
      fillRect(x, y, 2, rh, cDimmer)
    elif p mod 2 == 1:                           # by list position, so rows keep their shade while scrolling
      fillRect(x, y, w, rh, cStripe)
    let age = max(0'i64, now - st.t)
    let hc = heat(age)
    if not st.read: dot(x + cw * 1, y + rh / 2, 3, if st.cover >= 3: cHot else: cAccent)
    if st.star: text(x + cw * 1.8, y, "★", cStar, true)
    fillRect(x + cw * 3, y + 1, cw * 5 - 2, rh - 2, hc.withA(if st.read: 0.07 else: 0.2))
    textR(x + cw * 8 - 3, y, ageStr(age), if st.read: lerp(hc, cDim, 0.6) else: hc, not st.read)
    let f = addr feeds[st.feed]
    text(x + cw * 9, y, f.name.fit(11), if st.read: lerp(col(f.color), cDim, 0.6) else: col(f.color))
    if st.cover >= 2:
      text(x + cw * 21, y, "×" & $st.cover, if st.cover >= 3: cHot else: cWarn, true)
    if aiOn and st.aiDone and st.score > 0:
      let e = effInt(st[], now)                  # whole number; sorting uses the finer effScore
      text(x + cw * 25, y, $e, if e >= 8: cHot elif e >= 6: cText else: cDim, e >= 8)
    let hit = watchHit(st.title)
    let isSel = p == selPos
    let tc = if hit.len > 0: cHot elif isSel: cBright elif st.read: cDim else: cBright
    text(x + cw * hx.float32, y, st.title.fit(cols - hx - 1), tc, st.read.not or hit.len > 0 or isSel)
  # scrollbar
  if view.len > lyListRows and lyListRows > 0:
    let th = max(8'f32, lyH * lyListRows.float32 / view.len.float32)
    let ty = lyListY + (lyListRows.float32 * rh - th) * topPos.float32 / float32(max(1, view.len - lyListRows))
    fillRect(x + w - 3, ty, 2, th, cDimmer)

proc drawIntel(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cPanel)
  panelTitle(x, y0, w, "INTEL", false)
  if selPos >= view.len:
    text(x + cw, y0 + rh * 2, "no story selected", cDimmer)
    return
  let si = view[selPos]
  let st = addr stories[si]
  let f = addr feeds[st.feed]
  let cols = int(w / cw) - 2
  let bottom = y0 + h
  var y = y0 + rh * 1.5
  let tx = x + cw
  for ln in wrap(st.title, cols):
    if y + rh > bottom: break
    text(tx, y, ln, cBright, true)
    y += rh
  y += rh * 0.4
  proc kv(k, v: string, c: Color) =
    if y + rh > bottom: return
    text(tx, y, k, cDimmer, true)
    text(tx + cw * 6, y, v.fit(cols - 6), c)
    y += rh
  let age = max(0'i64, nowUnix() - st.t)
  kv("SRC", f.name & "  [" & f.cat & "]", col(f.color))
  kv("TIME", fromUnix(st.t).local.format("yyyy-MM-dd HH:mm") & "  (" & ageStr(age) & " ago)", heat(age))
  kv("LINK", hostOf(st.link) & st.link[min(st.link.len, st.link.find("://") + 3 + hostOf(st.link).len) .. ^1], cDim)
  if st.cover >= 2: kv("COVER", $st.cover & " sources", if st.cover >= 3: cHot else: cWarn)
  let hit = watchHit(st.title)
  if hit.len > 0: kv("WATCH", hit, cHot)
  if st.aiDone and st.score > 0:
    let e = effInt(st[], nowUnix())
    kv("AI", $clamp(int(round(aiScore(st[]))), 1, 10) & "/10  eff " & $e & "  " & st.cat & "  " & ContentTypes[st.ctype] &
       (if st.timeless: "  timeless" else: ""), if e >= 8: cHot else: cText)
    if st.hero.len > 0:
      var first = true
      for ln in wrap(st.hero, cols - 6):
        kv(if first: "HEAD" else: "", ln, cBright)
        first = false
    if st.aiSum.len > 0:
      var first = true
      for ln in wrap(st.aiSum, cols - 6):
        kv(if first: "SUM" else: "", ln, cText)
        first = false
  y += rh * 0.4
  # reserve bottom block: related + activity
  if relFor != st.id:
    relCache.setLen 0                       # computed once the cursor rests (WM_TIMER 2)
    SetTimer(hwnd, 2, 120, nil)
  let relRows = relCache.len
  let reserve = rh * float32(relRows + (if relRows > 0: 2 else: 0) + 5)
  hline(tx, y, w - cw * 2, cLine)
  y += rh * 0.3
  text(tx, y, "SUMMARY", cDimmer, true)
  y += rh
  if st.summary.len == 0:
    text(tx, y, "(no summary)", cDimmer)
  else:
    for ln in wrap(st.summary, cols):
      if y + rh > bottom - reserve: break
      text(tx, y, ln, cText)
      y += rh
  var by = bottom - reserve
  hline(tx, by, w - cw * 2, cLine)
  if relRows > 0:
    by += rh * 0.3
    text(tx, by, "ALSO COVERED BY", cDimmer, true)
    by += rh
    for ri in relCache:
      let rs = addr stories[ri]
      text(tx, by, feeds[rs.feed].name.fit(10), col(feeds[rs.feed].color))
      text(tx + cw * 11, by, rs.title.fit(cols - 11), cDim)
      by += rh
    by += rh * 0.3
  text(tx, by, "24H  " & f.name.fit(cols - 6), cDimmer, true)
  sparkBars(tx, by + rh + 2, w - cw * 2, rh * 2.2, f.spark, col(f.color))

const HelpLines = [
  "NAVIGATION", "  j k / arrows     move          gg G / Home End   first / last",
  "  Ctrl-d Ctrl-u    half page     5j  12G           counted moves",
  "  h l / Tab        focus sources <-> stories",
  "  n N              next / prev unread",
  "", "ACTIONS",
  "  Enter / o        open in browser (marks read)",
  "  m / Space        toggle read   M  mark all in view read",
  "  s                star          S  starred view",
  "  u                unread only   w  sort by AI score (coverage w/o AI) / time",
  "  a f x i t        sort by age / feed / x coverage / AI / title (again = reverse)",
  "                   or click a column title",
  "  y                copy link     p  toggle intel pane",
  "  r  /  R          refresh all / current scope",
  "  + -              font size",
  "", "COMMAND LINE",
  "  /text            live filter (Esc clears)",
  "  :add <url> [CAT] [name]   :del   :watch kw...   :sort hot|time",
  "  :sort hot|time|age|source|cover|ai|title",
  "  :font [name] N   :interval S   :read   :refresh   :q",
  "  :daemon remote <url> <token> [insecure] | local | never | test",
  "  :ai on|off | key <k> | model <m> | url <u> | api <style>",
  "  :ai min 0-10 | rerate | status",
  "  :ignore [word | /regex/]   :unignore ...   (matching headlines are hidden)",
  "", "  Esc closes this help"]

proc drawHelp(w, h: float32) =
  var cols = 0                                   # as wide as the longest line plus a margin on both sides
  for l in HelpLines: cols = max(cols, l.runeLen)
  cols = min(cols + 3, max(20, int(w / cw)))
  let rows = HelpLines.len + 2
  let bw = cw * float32(cols)
  let bh = rh * float32(rows)
  let x = max(0'f32, (w - bw) / 2)
  let y = max(0'f32, (h - bh) / 2)
  fillRect(x - 2, y - 2, bw + 4, bh + 4, cAccent)
  fillRect(x, y, bw, bh, cBar)
  for i, l in HelpLines:
    let head = l.len > 0 and l[0] != ' '
    text(x + cw, y + rh * float32(i + 1), l, if head: cAccent else: cText, head)

proc drawStatus(y, w: float32) =
  fillRect(0, y, w, rh, cBar)
  hline(0, y, w, cLine)
  let (label, c) = case mode
    of mNormal: (" NORMAL ", cAccent)
    of mSearch: (" SEARCH ", cWarn)
    of mCmd: (" COMMAND ", cHot)
  fillRect(0, y + 1, cw * float32(label.len), rh - 1, c)
  text(0, y, label, cBg, true)
  let x = cw * float32(label.len + 1)
  case mode
  of mSearch:
    text(x, y, "/" & query, cBright)
    fillRect(x + cw * float32(query.runeLen + 1), y + 3, cw * 0.6, rh - 6, cBright)
  of mCmd:
    text(x, y, ":" & cmdBuf, cBright)
    fillRect(x + cw * float32(cmdBuf.runeLen + 1), y + 3, cw * 0.6, rh - 6, cBright)
  of mNormal:
    if msg.len > 0: text(x, y, msg, cText)
    else: text(x, y, "? help   j/k move   Enter open   / search   : command   r refresh", cDimmer)
    if count > 0: textR(w - cw, y, $count, cWarn, true)
    else:
      let (at, bad) = aiStatus()
      let leftEnd = x + cw * float32((if msg.len > 0: msg else: "? help   j/k move   Enter open   / search   : command   r refresh").runeLen + 2)
      if at.len > 0 and leftEnd < w - cw * float32(at.runeLen + 1):     # dropped when the window is too narrow
        textR(w - cw, y, at, if bad or aiBusy: cWarn else: cDim)

template profile(slot: int, body: untyped) =
  if timing:
    let t0 = epochTime()
    body
    prof[slot] += (epochTime() - t0) * 1000
  else:
    body

proc renderInner()

proc render() =
  let t0 = epochTime()
  renderInner()
  if timing:
    let ms = (epochTime() - t0) * 1000
    inc frames
    frameLog.add ms

proc renderInner() =
  if not gfxHasTarget():
    if not gfxEnsureTarget(): return
  if timing and not timed: mark("target-ready")
  var rc: RECT
  GetClientRect(hwnd, addr rc)
  let w = float32(rc.right)
  let h = float32(rc.bottom)
  gfxBegin()
  clear(cBg)
  profile(0): drawHeader(w)
  let y0 = rh
  let y1 = h - rh
  let cols = w / cw
  let navW = if cols >= 70: floor(cw * 32) else: 0'f32
  let intelW = if showPreview and cols >= 130: floor(cw * 52) else: 0'f32
  lyNavX = 0
  lyNavW = navW
  lyCenX = navW
  lyCenW = w - navW - intelW
  lyY0 = y0
  lyH = y1 - y0
  if navW > 0:
    profile(1): drawNav(0, y0, navW, y1 - y0)
    vline(navW - 1, y0, y1 - y0, cLine)
  else:
    lyNavRows = 0
  profile(2): drawStories(navW, y0, lyCenW, y1 - y0)
  if intelW > 0:
    vline(w - intelW, y0, y1 - y0, cLine)
    profile(3): drawIntel(w - intelW + 1, y0, intelW - 1, y1 - y0)
  drawStatus(y1, w)
  if timing and not timed: mark("drawn")
  if showHelp: drawHelp(w, h)
  let tp = epochTime()
  if not gfxEnd():
    gfxDropTarget()
    invalidate()
  if timing: presentMsSum += (epochTime() - tp) * 1000
  if timing and not timed:
    timed = true
    mark("first-paint")
    writeFile(cfgDir / "timing.txt", marks)

# ---------------------------------------------------------------- window
proc onTick() =
  let now = nowUnix()
  if linkBuiltinActive() or noNet:     # in daemon mode the daemon fetches
    for i in 0 ..< feeds.len:
      if feeds[i].status != fsLoading and feeds[i].nextFetch <= now: enqueue i
  rollAiUsage()                        # midnight: the daily token counters restart
  startAi()                            # retries after a failed request, picks up older leftovers
  if dirtyCache: saveCache()
  let m = int(now div 60)
  if m != lastMinute:
    lastMinute = m
    recompute()
    invalidate()

proc rowAt(y: float32): int = int((y - lyListY) / rh)

proc wndProc(h: HWND, m: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case m
  of WM_PAINT:
    var ps: PAINTSTRUCT
    BeginPaint(h, addr ps)
    render()
    EndPaint(h, addr ps)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    gfxResize(uint32(lp and 0xFFFF), uint32((lp shr 16) and 0xFFFF))
    invalidate()
    return 0
  of WM_KEYDOWN:
    if onKeyDown(wp.int): return 0
  of WM_CHAR:
    let ch = wp.int
    if showHelp:
      if ch == 27 or ch == ord('q') or ch == ord('?'):
        showHelp = false
        invalidate()
      return 0
    if mode != mNormal: inputChar(ch)
    elif ch >= 32 and not ctrlDown(): normalChar(ch)
    return 0
  of WmDaemonTest:
    let (ok, m) = testChan.tryRecv()
    if ok:
      msg = m
      invalidate()
    return 0
  of WmFeedLink:
    onFeedLink()
    return 0
  of WmAiDone:
    onAiDone()
    return 0
  of WmResults:
    onResults()
    return 0
  of WM_TIMER:
    if wp == 3:
      KillTimer(h, 3)
      var busy = false
      for f in feeds:
        if f.status == fsLoading: busy = true
      if not busy:
        discard SetProcessWorkingSetSize(GetCurrentProcess(), cast[SIZE_T](-1), cast[SIZE_T](-1))
    elif wp == 2:
      KillTimer(h, 2)
      if selPos < view.len:
        relFor = stories[view[selPos]].id
        relCache = related(stories, view[selPos])
        invalidate()
    else: onTick()
    return 0
  of WM_MOUSEWHEEL:
    let delta = int(cast[int16]((wp shr 16) and 0xFFFF))
    if (wp and 0x8) != 0:       # Ctrl + wheel = zoom
      fontPt = clamp(fontPt + (if delta > 0: 1 else: -1), 8, 40)
      gfxFont(fontPref, float32(fontPt) * dpiScale)
    else:
      var pt: POINT
      GetCursorPos(addr pt)
      ScreenToClient(h, addr pt)
      let old = focus
      focus = if pt.x.float32 < lyNavW: 0 else: 1
      moveSel(-(delta div 120) * 3)
      if old != focus and false: discard
    invalidate()
    return 0
  of WM_MOUSEMOVE:
    let mx = float32(cast[int16](lp and 0xFFFF))
    let my = float32(cast[int16]((lp shr 16) and 0xFFFF))
    if not mouseTracked:
      var tme = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: h)
      mouseTracked = TrackMouseEvent(addr tme) != 0
    let row = if mx >= lyCenX and mx < lyCenX + lyCenW and my >= lyListY and
                 topPos + rowAt(my) < view.len: rowAt(my) else: -1
    if row != hoverRow:
      hoverRow = row
      invalidate()
    return 0
  of WM_MOUSELEAVE:
    mouseTracked = false
    if hoverRow != -1:
      hoverRow = -1
      invalidate()
    return 0
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    let mx = float32(cast[int16](lp and 0xFFFF))
    let my = float32(cast[int16]((lp shr 16) and 0xFFFF))
    if my >= lyY0 + rh:
      if mx < lyNavW:
        focus = 0
        let i = navTop + int((my - lyY0 - rh) / rh)
        if i >= 0 and i < nav.len and i != navSel:
          navSel = i
          rebuildView()
          topPos = 0
      elif mx >= lyCenX and mx < lyCenX + lyCenW:
        focus = 1
        if my < lyListY: sortBy(headerCol(mx - lyCenX))      # a column title
        else:
          let p = topPos + rowAt(my)
          if p >= 0 and p < view.len:
            selPos = p
            if m == WM_LBUTTONDBLCLK: openSel()
      invalidate()
    return 0
  of WM_DPICHANGED:
    dpiScale = float32(wp and 0xFFFF) / 96
    gfxFont(fontPref, float32(fontPt) * dpiScale)
    let r = cast[ptr RECT](lp)
    SetWindowPos(h, 0, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER or SWP_NOACTIVATE)
    invalidate()
    return 0
  of WM_DESTROY:
    KillTimer(h, 1)
    if timing:
      frameLog.sort()
      marks.add "frames " & $frames & " median " & formatFloat(frameLog[frameLog.len div 2], ffDecimal, 2) &
                "ms min " & formatFloat(frameLog[0], ffDecimal, 2) & "ms max " & formatFloat(frameLog[^1], ffDecimal, 2) &
                "ms avg-ms header/nav/stories/intel " & formatFloat(prof[0] / frames.float, ffDecimal, 1) & "/" &
                formatFloat(prof[1] / frames.float, ffDecimal, 1) & "/" & formatFloat(prof[2] / frames.float, ffDecimal, 1) & "/" &
                formatFloat(prof[3] / frames.float, ffDecimal, 1) & " present-avg " & formatFloat(presentMsSum / max(1, frames).float, ffDecimal, 2) & "ms stories " & $stories.len & NL
      writeFile(cfgDir / "timing.txt", marks)
    saveCache()
    saveConfig()
    if not noNet: stopLink()   # the thread only; the daemon keeps serving SignalGrid
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProc(h, m, wp, lp)

proc synth(n: int) =
  ## Benchmark helper: --synth N fills the model with N fake stories.
  randomize(42)
  const words = ["kernel", "rust", "nim", "exploit", "chip", "market", "ceasefire", "openssl", "gpu",
    "vulnerability", "release", "patch", "ransomware", "election", "satellite", "compiler", "quantum", "browser"]
  let now = nowUnix()
  for i in 0 ..< n:
    var s: Story
    s.feed = int32(i mod feeds.len)
    s.t = now - int64(i) * 40 - rand(30)
    s.title = ""
    for _ in 0 ..< 8 + rand(6): s.title.add words[rand(words.high)] & " "
    s.title = s.title.strip
    s.link = "https://example.com/" & $i
    s.summary = repeat("lorem ipsum dolor sit amet ", 15)
    s.read = rand(2) == 0
    s.id = fnv64($i)
    seen.incl s.id
    stories.add s

var preloader: Thread[void]

proc preloadMain() {.thread.} =
  discard d2dPreload()
  discard httpPreload()

proc main() =
  createThread(preloader, preloadMain)
  type Fn = proc(a: int): int32 {.stdcall.}
  let u32 = LoadLibraryA("user32.dll")
  let setAware = cast[proc(a: int): int32 {.stdcall.}](GetProcAddress(u32, "SetProcessDpiAwarenessContext"))
  if setAware != nil: discard setAware(-4)
  mark("main")
  cfgDir = getAppDir()               # feeds.txt, cache and the other files live next to the exe
  let oldDir = getEnv("APPDATA") / "SignalGrid"
  const hidden = [("cache.tsv", ".cache.tsv"), ("ai-usage.txt", ".ai-usage.txt"), ("daemon-feeds.txt", ".daemon-feeds.txt")]
  if not fileExists(cfgDir / "feeds.txt") and fileExists(oldDir / "feeds.txt"):
    try: copyFile(oldDir / "feeds.txt", cfgDir / "feeds.txt")      # one-time takeover from %APPDATA%, the old copies stay
    except CatchableError: discard
    for (name, dotted) in hidden:
      try: copyFile(oldDir / name, cfgDir / dotted)
      except CatchableError: discard
  for (name, dotted) in hidden:                                     # files of an earlier build without the leading dot
    if fileExists(cfgDir / name) and not fileExists(cfgDir / dotted):
      try: moveFile(cfgDir / name, cfgDir / dotted)
      except CatchableError: discard
  cfgPath = cfgDir / "feeds.txt"
  cachePath = cfgDir / ".cache.tsv"
  loadConfig()
  loadDroppedFeeds()
  var synthN = 0

  var i = 1
  while i <= paramCount():
    case paramStr(i)
    of "--synth":
      synthN = parseInt(paramStr(i + 1))
      noNet = true
      synthMode = true
      inc i
    of "--offline": noNet = true
    of "--min-ai":
      if i < paramCount():
        cliMinAi = clamp(parseInt(paramStr(i + 1)), 0, 10)
        inc i
    of "--timing": timing = true
    of "--gpu": useSoftware = false
    else: discard
    inc i
  if synthN > 0: synth(synthN) else: loadCache()
  loadAiUsage()
  sortAndCap()
  buildNav()
  recompute()
  rebuildView()
  mark("model-ready")

  initLock(jobLock)
  initLock(resLock)
  initCond(jobCond)

  mark("pre-class")
  let inst = GetModuleHandle(nil)
  var wc: WNDCLASSEX
  wc.cbSize = UINT(sizeof(WNDCLASSEX))
  wc.style = CS_HREDRAW or CS_VREDRAW or CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = inst
  wc.hCursor = LoadCursor(0, IDC_ARROW)
  wc.hbrBackground = CreateSolidBrush(RGB(13, 14, 17))
  wc.lpszClassName = L"SignalGridWnd"
  RegisterClassEx(addr wc)
  mark("class-registered")
  hwnd = CreateWindowEx(0, L"SignalGridWnd", L"SignalGrid", WS_OVERLAPPEDWINDOW,
                        CW_USEDEFAULT, CW_USEDEFAULT, 1600, 900, 0, 0, inst, nil)
  mark("window-created")
  let dwm = LoadLibraryA("dwmapi.dll")
  if dwm != 0:
    let setAttr = cast[proc(h: HWND, a: DWORD, v: pointer, s: DWORD): int32 {.stdcall.}](GetProcAddress(dwm, "DwmSetWindowAttribute"))
    if setAttr != nil:
      var dark = 1'i32
      discard setAttr(hwnd, 20, addr dark, 4)           # dark title bar
      var cap = 0x00110e0d'i32                         # caption colour (Win11): #0d0e11 as BGR
      discard setAttr(hwnd, 35, addr cap, 4)
  let gd = cast[proc(h: HWND): UINT {.stdcall.}](GetProcAddress(u32, "GetDpiForWindow"))
  if gd != nil: dpiScale = float32(gd(hwnd)) / 96
  joinThread(preloader)
  mark("libs-ready")
  if not gfxInit(cast[pointer](hwnd), fontPref, float32(fontPt) * dpiScale):
    MessageBox(0, L"Direct2D/DirectWrite initialisation failed.", L"SignalGrid", MB_ICONERROR)
    return
  mark("d2d-ready")
  # window was created at default DPI scaling; resize to the physical-pixel size we want
  var wa: RECT
  SystemParametersInfo(SPI_GETWORKAREA, 0, addr wa, 0)
  let ww = min(int32(1500 * dpiScale), wa.right - wa.left)
  let wh = min(int32(900 * dpiScale), wa.bottom - wa.top)
  SetWindowPos(hwnd, 0, wa.left + (wa.right - wa.left - ww) div 2, wa.top + (wa.bottom - wa.top - wh) div 2,
               ww, wh, SWP_NOZORDER)
  render()                       # first frame is drawn while the window is still hidden
  ShowWindow(hwnd, SW_SHOW)
  if timing:
    mark("shown")
    writeFile(cfgDir / "timing.txt", marks)

  for k in 0 ..< Workers: createThread(threads[k], workerMain, k)
  SetTimer(hwnd, 1, 30000, nil)
  if noNet:
    refreshAll()
  else:
    # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own
    # fetching when there is no daemon
    startLink(LinkConfig(appId: DaemonAppId, workDir: cfgDir, intervalMinutes: max(1, interval div 60), maxAgeDays: 0,
                         setting: (if feedDaemonOff: dsNever elif daemonUrl.len > 0: dsRemote else: dsAuto),
                         remoteUrl: daemonUrl, remoteToken: daemonToken, remoteInsecure: daemonInsecure,
                         remoteCall: remoteCall, feeds: toEntries(feeds),
                         hwnd: int(hwnd), msg: WmFeedLink))

  var mm: MSG
  while GetMessage(addr mm, 0, 0, 0) > 0:
    TranslateMessage(addr mm)
    DispatchMessage(addr mm)

main()
