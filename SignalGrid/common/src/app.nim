## SignalGrid - keyboard-first, ultra-dense RSS/Atom terminal: the platform-neutral application.
## State, config/cache, commands, key handling and all drawing live here. A platform (Windows/ or Linux/) provides
## the modules `gfx` (drawing + cell metrics), `http` and `platform` (window, timers, clipboard) and calls the
## `app*` entry points at the end of this file from its window loop.
import std/[os, strutils, times, tables, sets, algorithm, locks, math, random, sequtils]
from std/unicode import runeLen, toLower, toUpper
import feedlink
from feedcore/feedrules import stripUtmSource
from feedbackend import FeedMode, DaemonSetting, FeedInfo, fmBuiltin, fmDaemon, dsAuto, dsNever, dsRemote
from feedsdb import DbArticle
import types, feedload, http, gfx, analytics, daemonfeed, ai, uitypes, platform
import feedmatrix/prefs/theme

# ---------------------------------------------------------------- constants
const
  MaxStories = 5000
  Workers = 4

type
  NavKind = enum nkAll, nkStar, nkLater, nkCat, nkFeed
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
const SignalGridPalette = Palette(dark: true, bg: 0x0d0e11, panel: 0x101216, bar: 0x0a0b0d, row: 0x14171c, line: 0x1f232b,
  text: 0xc9d1d9, bright: 0xf0f6fc, dim: 0x6e7681, dimmer: 0x3d434c, accent: 0x58a6ff,
  stripe: 0x14171c,   # every second list row, barely lighter than panel
  hover: 0x1d2735,    # list row under the mouse: clearly lighter than the stripes, calmer than the selection
  sel: 0x254a78,      # selected row, pane focused: clearly stronger than hover
  selDim: 0x2a3441,   # selected row, pane not focused
  hot: 0xff7b3a, good: 0x3fb950, bad: 0xf85149, warn: 0xd29922, star: 0xf2cc60,
  heat: [0xff5722u32, 0xff9800u32, 0xffca28u32, 0x9ccc65u32, 0x26a69au32, 0x546e7au32])

var
  themeName = "signalgrid"       # :theme, @theme: "signalgrid" or one of FeedMatrix's Palettes
  activePalette*: Palette        # the platform reads bg / dark for the window background and title bar
  cBg, cPanel, cBar, cRow, cLine, cText, cBright, cDim, cDimmer, cAccent, cStripe, cHover, cSel, cSelDim: Color
  cHot, cGood, cBad, cWarn, cStar: Color

proc applyTheme(name: string): bool =
  ## Sets the colours of theme `name`; false (nothing changed) for an unknown name.
  var (ok, t) = palette(name)
  if name == "signalgrid": (ok, t) = (true, SignalGridPalette)
  if not ok: return false
  themeName = name
  activePalette = t
  cBg = col(t.bg); cPanel = col(t.panel); cBar = col(t.bar); cRow = col(t.row); cLine = col(t.line)
  cText = col(t.text); cBright = col(t.bright); cDim = col(t.dim); cDimmer = col(t.dimmer); cAccent = col(t.accent)
  cStripe = col(t.stripe); cHover = col(t.hover); cSel = col(t.sel); cSelDim = col(t.selDim)
  cHot = col(t.hot); cGood = col(t.good); cBad = col(t.bad); cWarn = col(t.warn); cStar = col(t.star)
  true

discard applyTheme("signalgrid")

# ---------------------------------------------------------------- state (UI thread only)
var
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
  fontPref = DefaultFont
  fontPt = 13
  denseLight = false            # :dense light: rows +15 %, INTEL text indented two cells (FeedMatrix's light layout)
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
  tipRow = -1                    # row whose summary tooltip is shown (after the mouse rested), -1 = none
  hoverX, hoverY = 0'f32         # last mouse position, anchor of the tooltip
  pushedFeeds: HashSet[string]   # feeds.txt urls already subscribed at the daemon this run (no resending after a failure)
  droppedFeeds: HashSet[string]  # urls the last run subscribed at the daemon that feeds.txt no longer lists: to unsubscribe
  daemonUrl, daemonToken = ""    # `@feeddaemon remote <url> <token> [insecure]`: the external (Linux) daemon over HTTP
  daemonInsecure = false         # accept its untrusted / self-signed TLS certificate
  aiCfg = defaultAiCfg()         # `@ai ...` directives: AI rating of the headlines (ai.nim)
  aiTouched = false              # an @ai directive was read or set: saveConfig writes the block
  aiBusy = false                 # one rating request in flight
  aiClustering = false           # ... and it is a merge request
  aiMergeNext = false            # rating and merge requests take turns, so a long rating backlog cannot starve merging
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
proc mark*(name: string) =
  ## startup profiling: ms since process creation (only used with --timing)
  marks.add name & " " & $sinceStartMs() & "ms" & NL

proc doFetch(job: Job): FetchResult =
  let t0 = epochTime()
  result.url = job.url
  let r = loadFeed(job.url, job.etag, job.lastMod, nowUnix())
  result.ok = r.ok
  result.notModified = r.notModified
  result.err = r.err
  result.etag = r.etag
  result.lastMod = r.lastMod
  result.items = r.items
  result.ms = int((epochTime() - t0) * 1000)

proc workerMain(id: int) {.thread.} =
  discard id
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
      postUi(umResults)

proc enqueue(feedIndex: int) =
  if noNet or feeds[feedIndex].status == fsLoading: return
  feeds[feedIndex].status = fsLoading
  acquire(jobLock)
  jobQ.add Job(url: feeds[feedIndex].url, etag: feeds[feedIndex].etag, lastMod: feeds[feedIndex].lastMod)
  release(jobLock)
  signal(jobCond)

# ---------------------------------------------------------------- helpers
proc hsl(h, saturation, lightness: float32): uint32 =
  proc f(n: float32): float32 =
    let k = (n + h / 30) mod 12
    let chroma = saturation * min(lightness, 1 - lightness)
    lightness - chroma * max(-1'f32, min(min(k - 3, 9 - k), 1'f32))
  (uint32(f(0) * 255) shl 16) or (uint32(f(8) * 255) shl 8) or uint32(f(4) * 255)

proc feedColor(name: string): uint32 =
  hsl(float32(fnv64(name) mod 360), 0.55, (if activePalette.dark: 0.68 else: 0.40))   # light themes: dark enough to read on white

proc ageStr(seconds: int64): string =
  if seconds < 60: "now"
  elif seconds < 3600: $(seconds div 60) & "m"
  elif seconds < 86400: $(seconds div 3600) & "h"
  elif seconds < 86400 * 14: $(seconds div 86400) & "d"
  else: $(seconds div 86400 div 7) & "w"

proc heat(age: int64): Color =
  const stops = [0'i64, 900, 3600, 21600, 86400, 259200]   # now, 15 min, 1 h, 6 h, 1 day, 3 days: the palette's heat colours
  let colors = activePalette.heat
  if age >= stops[^1]: return col(colors[^1])
  for i in 1 ..< stops.len:
    if age < stops[i]:
      let t = float32(age - stops[i - 1]) / float32(stops[i] - stops[i - 1])
      return lerp(col(colors[i - 1]), col(colors[i]), t)
  col(colors[^1])

proc watchHit(title: string): string =
  if watch.len == 0: return
  let t = title.toLowerAscii
  for w in watch:
    if w in t: return w

proc cats(): seq[string] =
  for f in feeds:
    if f.cat notin result: result.add f.cat

proc hostOf(url: string): string =
  var s = url
  let p = s.find("://")
  if p >= 0: s = s[p + 3 .. ^1]
  let e = s.find({'/', '?', ':'})
  if e >= 0: s = s[0 ..< e]
  if s.startsWith("www."): s = s[4 .. ^1]
  s

proc feedByUrl(url: string): int =
  for i in 0 ..< feeds.len:
    if feeds[i].url == url: return i
  -1

proc applyFont() =
  gfxFont(fontPref, float32(fontPt) * dpiScale)
  if denseLight:
    let t = ceil(rh * 1.15)
    tOff += (t - rh) / 2
    rh = t

# ---------------------------------------------------------------- persistence
proc saveConfig() =
  if synthMode: return
  var s = "# SignalGrid feeds:  CATEGORY | NAME | URL\n"
  s.add "@interval " & $interval & "\n@font " & fontPref & " " & $fontPt & "\n"
  s.add "@theme " & themeName & "\n"
  s.add "@dense " & (if denseLight: "light" else: "normal") & "\n"
  s.add "@sort " & (if sortCol != scNone: $sortCol & (if sortRev: " rev" else: "") elif sortHot: "hot" else: "time") & "\n"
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
  for line in readFile(pushedPath()).splitLines:
    let u = line.strip
    if u.len > 0 and u notin listed: droppedFeeds.incl u

proc savePushedFeeds() =
  var s = ""
  for f in feeds: s.add f.url & "\n"
  try: writeFile(pushedPath(), s) except IOError: discard

proc loadConfig() =
  if not fileExists(cfgPath):
    # first start: the feed list is the `feeds.txt` shipped next to the exe (or in the project folder above build/, or common/feeds.txt)
    let dir = getAppDir()
    var seeded = false
    for src in [dir / "feeds.txt", dir.parentDir / "feeds.txt", dir.parentDir.parentDir / "common" / "feeds.txt"]:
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
      of "@theme": (if p.len > 1: discard applyTheme(p[1].toLowerAscii))
      of "@dense": denseLight = p.len > 1 and p[1].toLowerAscii == "light"
      of "@sort":                          # `@sort time|hot|scAge [rev]`: the order the user left the list in
        if p.len > 1:
          sortHot = p[1] == "hot"
          sortCol = parseEnum[SortCol](p[1], scNone)
          sortRev = sortCol != scNone and p.len > 2 and p[2] == "rev"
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
  for story in stories:
    if story.feed < 0 or story.feed >= feeds.len.int32: continue
    s.add story.id.toHex(16); s.add '\t'
    s.add feeds[story.feed].url; s.add '\t'
    s.add $story.t; s.add '\t'
    s.add (if story.read: "r" else: "") & (if story.star: "s" else: "") & (if story.later: "l" else: ""); s.add '\t'
    s.add clean(story.title); s.add '\t'
    s.add clean(story.link); s.add '\t'
    s.add clean(story.summary); s.add '\t'
    s.add formatFloat(story.score.float / 100, ffDecimal, 2); s.add '\t'      # AI score, two decimals
    s.add (if story.aiDone: "d" else: "") & (if story.timeless: "t" else: "") & (if story.clustered: "c" else: ""); s.add '\t'
    s.add $story.aiTries; s.add '\t'
    s.add $story.ctype; s.add '\t'
    s.add (if story.lead != 0: story.lead.toHex(16) else: ""); s.add '\t'
    s.add clean(story.cat); s.add '\t'
    s.add clean(story.aiSum); s.add '\t'
    s.add clean(story.hero); s.add '\t'
    s.add clean(story.kw); s.add '\n'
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
      s.later = 'l' in p[3]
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
        s.clustered = 'c' in p[8]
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
    let feedIndex = stories[i].feed
    inc feeds[feedIndex].total
    if not stories[i].read: inc feeds[feedIndex].unread
    let h = (now - stories[i].t) div 3600
    if h < 24: inc feeds[feedIndex].spark[23 - h]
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
  let navItem = if nav.len > 0: nav[navSel] else: NavItem(kind: nkAll)
  let catName = if navItem.kind == nkCat: navItem.label else: ""
  for i in 0 ..< stories.len:
    let s = addr stories[i]
    case navItem.kind
    of nkStar: (if not s.star: continue)
    of nkLater: (if not s.later: continue)
    of nkCat: (if feeds[s.feed].cat != catName: continue)
    of nkFeed: (if s.feed != navItem.idx.int32: continue)
    of nkAll: discard
    if unreadOnly and s.read and not s.star and not s.later: continue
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
    view.sort(proc(left, right: int32): int =
      var c = case col
        of scAge: cmp(stories[right].t, stories[left].t)            # youngest first
        of scSource: cmpIgnoreCase(feeds[stories[left].feed].name, feeds[stories[right].feed].name)
        of scCover: cmp(stories[right].cover, stories[left].cover)  # most sources first
        of scAi: cmp(eff[right], eff[left])                         # highest score first
        of scTitle: cmpIgnoreCase(stories[left].title, stories[right].title)
        else: 0
      if rev: c = -c
      if c != 0: c else: cmp(stories[right].t, stories[left].t))
  elif sortHot:
    # AI score with freshness / coverage adjustments (without the AI: coverage scaled by age), then coverage, then time
    let useAi = aiActive()
    var eff = newSeq[float](stories.len)
    for v in view:
      eff[v] = if useAi: effScore(stories[v], tnow) else: heuristicScore(stories[v].cover.int, max(0'i64, tnow - stories[v].t))
    view.sort(proc(left, right: int32): int =
      if eff[left] != eff[right]: return cmp(eff[right], eff[left])
      let coverA = stories[left].cover.int
      let coverB = stories[right].cover.int
      if coverA != coverB: cmp(coverB, coverA) else: cmp(stories[right].t, stories[left].t))
  foldDuplicates(stories, view, unreadOnly, byTitle = not aiActive())   # without the AI: fold by title words
  selPos = 0
  if keep != 0:
    var kept = -1                                  # the selected story, even when a copy of it now stands in its row
    for i in 0 ..< stories.len:
      if stories[i].id == keep:
        kept = i
        break
    if kept >= 0:
      for i, v in view:
        if sameStory(stories[v], stories[kept]):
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
  saveConfig()
  let ascending = sortUp(c, sortRev)
  msg = "sort: " & sortName(c) & " " & (case c
    of scAge: (if ascending: "newest first" else: "oldest first")
    of scSource, scTitle: (if ascending: "A-Z" else: "Z-A")
    else: (if ascending: "low to high" else: "high to low"))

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
  nav.add NavItem(kind: nkLater, label: "LATER")
  for c in cats():
    nav.add NavItem(kind: nkCat, label: c)
    for i in 0 ..< feeds.len:
      if feeds[i].cat == c: nav.add NavItem(kind: nkFeed, idx: i, label: feeds[i].name)
  navSel = clamp(navSel, 0, nav.high)

proc sortAndCap() =
  stories.sort(proc(left, right: Story): int = cmp(right.t, left.t))
  if stories.len > MaxStories:
    var kept: seq[Story]
    var plain = 0
    for s in stories.mitems:
      if s.star or s.later or plain < MaxStories:
        if not (s.star or s.later): inc plain
        kept.add move(s)
    stories = kept

proc scopeFeeds(): seq[int] =
  let navItem = nav[navSel]
  for i in 0 ..< feeds.len:
    case navItem.kind
    of nkCat: (if feeds[i].cat == navItem.label: result.add i)
    of nkFeed: (if i == navItem.idx: result.add i)
    else: result.add i

# ---------------------------------------------------------------- AI rating
type AiArgs = (AiCfg, seq[AiItem], seq[string], seq[AiItem], string, bool)
var
  aiChan: Channel[AiOutcome]
  aiThread: Thread[AiArgs]
  aiStarted = false
aiChan.open()

proc aiMain(a: AiArgs) {.thread.} =
  {.cast(gcsafe).}:
    aiChan.send(if a[5]: clusterBatch(a[0], a[1]) else: rateBatch(a[0], a[1], a[2], a[3], a[4]))
    postUi(umAiDone)

proc aiCategories(): seq[string] =
  for s in stories:
    if s.cat.len > 0 and s.cat notin result: result.add s.cat

proc launchAi(args: AiArgs) =
  aiBusy = true
  aiClustering = args[5]
  if aiStarted: joinThread(aiThread)
  aiStarted = true
  createThread(aiThread, aiMain, args)

proc startCluster(tnow: int64): bool =
  ## Lets the model merge rows that report the same event; false when there is nothing to compare.
  let idx = clusterCandidates(stories, aiCfg, tnow)
  if idx.len == 0: return false
  var items: seq[AiItem]
  for n, i in idx: items.add AiItem(id: n + 1, title: clusterLine(stories[i]))
  aiKeys = idx.mapIt(stories[it].id)
  launchAi((aiCfg, items, @[], @[], "", true))
  true

proc startAi(scanJunk = false) =
  ## Rates the stories that have no rating yet in one request (single flight). Nothing happens without a key.
  if aiBusy or not aiActive(): return
  let tnow = nowUnix()
  if scanJunk and markJunk(stories, aiCfg, tnow) > 0: dirtyCache = true
  let idx = pendingForAi(stories, aiCfg, tnow)
  if idx.len == 0 or aiMergeNext:
    aiMergeNext = false
    if startCluster(tnow) or idx.len == 0: return
  var names: seq[string]
  for f in feeds: names.add f.name
  let items = toAiItems(stories, idx, names, tnow, aiCfg.snippetChars)
  let ctx = knownContext(stories, names, idx, idx, tnow)
  aiKeys = idx.mapIt(stories[it].id)
  aiKnownKeys = ctx.indices.mapIt(stories[it].id)
  launchAi((aiCfg, items, aiCategories(), ctx.items, now().format("yyyy-MM-dd HH:mm dddd"), false))
  aiMergeNext = true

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
  let today = aiToday()
  if today != aiDay:
    aiDay = today
    aiReqs = 0
    aiPrompt = 0
    aiCached = 0
    aiCompl = 0

proc onAiDone() =
  let (got, outcome) = aiChan.tryRecv()
  if not got: return
  aiBusy = false
  var byId = initTable[uint64, int]()
  for i, s in stories: byId[s.id] = i          # the list may have been re-sorted while the request ran
  let batch = aiKeys.mapIt(byId.getOrDefault(it, -1))
  if aiClustering: applyClusters(stories, batch, outcome)
  else: applyRatings(stories, batch, outcome, aiKnownKeys.mapIt(byId.getOrDefault(it, -1)))
  aiKeys.setLen 0
  aiKnownKeys.setLen 0
  dirtyCache = true
  if outcome.ok:
    aiRated += outcome.ratings.len
    aiLastErr = ""
    rollAiUsage()
    inc aiReqs
    aiPrompt += outcome.promptTokens
    aiCached += outcome.cachedTokens
    aiCompl += outcome.completionTokens
    saveAiUsage()
  else:
    aiLastErr = outcome.error
  recompute()                                  # coverage uses the new keywords
  rebuildView(currentId())
  invalidate()
  if outcome.ok: startAi()                           # more than one batch may be pending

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
    let feedIndex = feedByUrl(r.url)
    if feedIndex < 0: continue
    feeds[feedIndex].ms = r.ms
    feeds[feedIndex].lastFetch = now
    if r.ok:
      feeds[feedIndex].status = fsOk
      feeds[feedIndex].err = ""
      feeds[feedIndex].nextFetch = now + interval
      if r.etag.len > 0: feeds[feedIndex].etag = r.etag
      if r.lastMod.len > 0: feeds[feedIndex].lastMod = r.lastMod
    else:
      feeds[feedIndex].status = fsErr
      feeds[feedIndex].err = r.err
      feeds[feedIndex].nextFetch = now + min(interval, 180)
      inc failed
    for item in r.items.mitems:
      if item.id in seen: continue
      seen.incl item.id
      item.feed = int32(feedIndex)
      stories.add move(item)
      inc added
  let keep = currentId()
  if added > 0:
    sortAndCap()
    dirtyCache = true
  recompute()
  startAi(added > 0)
  rebuildView(keep)
  setTimer(3, 4000)                   # trim the working set once the fetch round has settled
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
    let feedIndex = feedByUrl(row.feedUrl)
    if feedIndex < 0 or row.url.len == 0 or row.url in links: continue
    var s = toStory(row, int32(feedIndex), now)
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
    let (ok, event) = linkPoll()
    if not ok: break
    feedStatus = event.status
    if event.feedsChanged and adoptDaemonFeeds(feeds, event.feeds, feedColor, droppedFeeds):
      buildNav()
      saveConfig()
    if event.modeChanged and event.mode == fmBuiltin: refreshAll()   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if daemonUrl.len > 0 and not feedDaemonOff:
      # external daemon: the pulled articles come with the event, there is no local feeds.db
      if event.newData:
        ingestRows(event.articles)
        saveCache()
        linkAck(event.upTo)
        linkRequestInfo()
    elif event.newData or (event.modeChanged and event.mode == fmDaemon):
      takeDaemonRows()
      if event.newData:
        saveCache()
        linkAck(event.upTo)               # the stories are in memory and saved: acknowledge exactly that far
      linkRequestInfo()
    if event.infoValid:
      let now = nowUnix()
      for i in event.info:
        let feedIndex = feedByUrl(i.url)
        if feedIndex >= 0: feeds[feedIndex].applyInfo(i, now)
      if event.mode == fmDaemon and not noNet:
        # feeds.txt is only handed over once (empty daemon): subscribe what the daemon lacks, e.g. feeds added by editing the file
        var held: HashSet[string]
        for i in event.info: held.incl i.url
        var sent = false
        for f in feeds:
          if f.url notin held and f.url notin pushedFeeds:
            pushedFeeds.incl f.url
            linkAddFeed(f.url, f.name)
            sent = true
        if event.info.len > 0:                      # an empty answer may be a failed query: decide nothing then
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

proc deleteFeed(feedIndex: int) =
  if not noNet: linkRemoveFeed(feeds[feedIndex].url)
  var kept: seq[Story]
  for s in stories.mitems:
    if s.feed == feedIndex.int32: continue
    if s.feed > feedIndex.int32: dec s.feed
    kept.add move(s)
  stories = kept
  feeds.delete(feedIndex)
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
  postUi(umDaemonTest)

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
        s.clustered = false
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
  of "q", "quit", "exit": quitApp()
  of "r", "refresh": refreshAll()
  of "add":
    if p.len < 2 or not p[1].startsWith("http"):
      msg = "usage: :add <url> [category] [name...]"
      return
    let url = stripUtmSource(p[1])
    if feedByUrl(url) >= 0:
      msg = "feed already present"
      return
    if feeds.len >= 64:
      msg = "feed limit (64) reached"
      return
    let cat = if p.len > 2: p[2].toUpperAscii else: "MISC"
    let name = if p.len > 3: p[3 .. ^1].join(" ") else: hostOf(url)
    feeds.add Feed(cat: cat, name: name, url: url, color: feedColor(name))
    buildNav()
    saveConfig()
    if linkBuiltinActive() or noNet: enqueue(feeds.high)
    if not noNet: linkAddFeed(url, name)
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
        applyFont()
        saveConfig()
      except ValueError: msg = "usage: :font [name] <size>"
  of "dense":
    let arg = if p.len > 1: p[1].toLowerAscii else: ""
    if arg in ["normal", "light"]:
      denseLight = arg == "light"
      applyFont()
      saveConfig()
    msg = "dense " & (if denseLight: "light" else: "normal") & "  (:dense normal|light)"
  of "theme":
    if p.len > 1 and applyTheme(p[1].toLowerAscii):
      for f in feeds.mitems: f.color = feedColor(f.name)   # source colours follow light / dark
      titleBar(activePalette.dark, activePalette.bg)
      saveConfig()
      msg = "theme " & themeName
    else:
      msg = "theme: " & themeName & "  (:theme signalgrid|" & Palettes.mapIt(it[0]).join("|") & ")"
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
      saveConfig()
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
  let sortOffset = min(2, rows div 4)
  if selPos < topPos + sortOffset: topPos = max(0, selPos - sortOffset)
  if selPos > topPos + rows - 1 - sortOffset: topPos = max(0, selPos - rows + 1 + sortOffset)

proc ensureNavVisible() =
  let rows = max(1, lyNavRows)
  if navSel < navTop: navTop = navSel
  if navSel >= navTop + rows: navTop = navSel - rows + 1

proc moveSel(delta: int) =
  if focus == 0:
    let n = clamp(navSel + delta, 0, nav.high)
    if n != navSel:
      navSel = n
      ensureNavVisible()
      rebuildView()
      topPos = 0
  elif view.len > 0:
    selPos = clamp(selPos + delta, 0, view.high)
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
  if ch >= 128: return
  let c = chr(ch)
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
  of 'b':
    if selPos < view.len:
      let i = view[selPos]
      stories[i].later = not stories[i].later
      dirtyCache = true
  of 'B':
    navSel = (if nav[navSel].kind == nkLater: 0 else: 2)
    ensureNavVisible()
    rebuildView()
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
    saveConfig()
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
    applyFont()
  of '-':
    fontPt = max(8, fontPt - 1)
    applyFont()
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
    let blue = s[^1].ord
    s.setLen(s.len - 1)
    if (blue and 0xC0) != 0x80: break

proc inputChar(ch: int) =
  let target = if mode == mSearch: addr query else: addr cmdBuf
  case ch
  of 27:
    if mode == mSearch:
      query = ""
      rebuildView()
    mode = mNormal
  of 13:
    let currentMode = mode
    mode = mNormal
    if currentMode == mCmd:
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

proc onKeyDown(key: Key, letter: char = '\0'): bool =
  ## `letter`: the upper-case letter of a key (only for kLetter, used with Ctrl). Returns true when handled.
  if showHelp:
    showHelp = false
    invalidate()
    return true
  if mode != mNormal:
    return key in {kUp, kDown}
  let half = max(1, (if focus == 1: listRows() else: lyNavRows) div 2)
  case key
  of kDown: moveSel(max(1, count))
  of kUp: moveSel(-max(1, count))
  of kPageDown: moveSel(listRows() - 1)
  of kPageUp: moveSel(-(listRows() - 1))
  of kHome: gotoSel(0)
  of kEnd: gotoSel(if focus == 0: nav.high else: view.high)
  of kEnter:
    if focus == 0: focus = 1 else: openSel()
  of kEsc:
    if query.len > 0:
      query = ""
      rebuildView(currentId())
    elif unreadOnly:
      unreadOnly = false
      rebuildView(currentId())
    else: focus = 1
  of kTab: focus = 1 - focus
  of kF1: showHelp = true
  of kLeft: focus = 0
  of kRight: focus = 1
  of kSpace:
    if selPos < view.len:
      let i = view[selPos]
      markRead(i, not stories[i].read)
  of kLetter:
    if not ctrlDown(): return false
    case letter
    of 'D': moveSel(half)
    of 'U': moveSel(-half)
    of 'F': mode = mSearch
    of 'L': refreshAll()
    else: return false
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
  let barWidth = w / vals.len.float32
  for i, v in vals:
    let barHeight = if v == 0: 1'f32 else: max(2'f32, h * v.float32 / mx.float32)
    fillRect(x + i.float32 * barWidth, y + h - barHeight, max(1'f32, barWidth - 1), barHeight, if v == 0: cDimmer else: c)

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
    let navItem = nav[i]
    if i == navSel:
      fillRect(x, y, w, rh, if focus == 0: cSel else: cSelDim)
      fillRect(x, y, 2, rh, cAccent)
    case navItem.kind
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
    of nkLater:
      var n = 0
      for s in stories:
        if s.later: inc n
      text(x + cw, y, "» LATER", cStar, true)
      if n > 0: textR(x + w - cw, y, $n, cStar)
    of nkCat:
      var u = 0
      for f in feeds:
        if f.cat == navItem.label: u += f.unread
      text(x + cw, y, navItem.label, cDim, true)
      hline(x + cw * float32(navItem.label.len + 2), y + rh / 2, w - cw * float32(navItem.label.len + 2) - cw * 6, cLine)
      if u > 0: textR(x + w - cw, y, $u, cText)
    of nkFeed:
      let f = addr feeds[navItem.idx]
      let statusColor = case f.status
        of fsOk: cGood
        of fsErr: cBad
        of fsLoading: cWarn
        else: cDimmer
      dot(x + cw * 1.5, y + rh / 2, 3, statusColor)
      let nameCols = max(4, cols - 3 - 4 - 9)
      text(x + cw * 3, y, navItem.label.fit(nameCols), if f.unread > 0: cText else: cDim)
      if f.unread > 0: textR(x + w - cw * 9.5, y, $f.unread, cAccent, true)
      sparkBars(x + w - cw * 9, y + 3, cw * 8, rh - 6, f.spark, col(f.color))

proc drawStories(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cBg)
  panelTitle(x, y0, w, "STORIES", focus == 1)
  var info = nav[navSel].label
  let activeSort = if sortCol == scAi and not aiActive(): scCover else: sortCol   # AI column hidden: sorted by coverage
  if unreadOnly: info.add "  [unread]"
  if sortCol != scNone: info.add "  [by " & sortName(activeSort) & "]"
  elif sortHot: info.add (if aiActive(): "  [score]" else: "  [coverage]")
  if query.len > 0: info.add "  /" & query
  text(x + cw * 10, y0, info, cDim)
  textR(x + w - cw, y0, (if view.len == 0: "0" else: $(selPos + 1)) & "/" & $view.len, cDim)
  let headerY = y0 + rh
  fillRect(x, headerY, w, rh, cPanel)
  let cols = int(w / cw)
  let aiOn = aiActive()
  proc colTitle(cx: float32, c: SortCol, label: string) =
    ## column title; the active sort column is highlighted with an arrow (up = ascending)
    let act = activeSort == c
    text(x + cw * cx, headerY, label, if act: cAccent else: cDimmer, true)
    if act: text(x + cw * (cx + label.runeLen.float32), headerY, if sortUp(sortCol, sortRev): "▲" else: "▼", cAccent, true)
  colTitle(3, scAge, "AGE")
  colTitle(9, scSource, "SOURCE")
  colTitle(21, scCover, "×")
  if aiOn: colTitle(25, scAi, "AI")
  let headlineColumn = if aiOn: 28 else: 25      # headline column
  colTitle(headlineColumn.float32, scTitle, "HEADLINE")
  lyListY = headerY + rh
  lyListRows = int((y0 + h - lyListY) / rh)
  ensureVisible()
  let now = nowUnix()
  for r in 0 ..< lyListRows:
    let p = topPos + r
    if p >= view.len: break
    let story = addr stories[view[p]]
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
    let age = max(0'i64, now - story.t)
    let heatColor = heat(age)
    if not story.read: dot(x + cw * 1, y + rh / 2, 3, if story.cover >= 3: cHot else: cAccent)
    if story.star: text(x + cw * 1.8, y, "★", cStar, true)
    elif story.later: text(x + cw * 1.8, y, "»", cStar, true)
    fillRect(x + cw * 3, y + 1, cw * 5 - 2, rh - 2, heatColor.withA(if story.read: 0.07 else: 0.2))
    textR(x + cw * 8 - 3, y, ageStr(age), if story.read: lerp(heatColor, cDim, 0.6) else: heatColor, not story.read)
    let f = addr feeds[story.feed]
    text(x + cw * 9, y, f.name.fit(11), if story.read: lerp(col(f.color), cDim, 0.6) else: col(f.color))
    if story.cover >= 2:
      text(x + cw * 21, y, "×" & $story.cover, if story.cover >= 3: cHot else: cWarn, true)
    if aiOn and story.aiDone and story.score > 0:
      let effective = effInt(story[], now)                  # whole number; sorting uses the finer effScore
      text(x + cw * 25, y, $effective, if effective >= 8: cHot elif effective >= 6: cText else: cDim, effective >= 8)
    let hit = watchHit(story.title)
    let isSel = p == selPos
    let textColor = if hit.len > 0: cHot elif isSel: cBright elif story.read: cDim else: cBright
    text(x + cw * headlineColumn.float32, y, story.title.fit(cols - headlineColumn - 1), textColor, story.read.not or hit.len > 0 or isSel)
  # scrollbar
  if view.len > lyListRows and lyListRows > 0:
    let thumbHeight = max(8'f32, lyH * lyListRows.float32 / view.len.float32)
    let ty = lyListY + (lyListRows.float32 * rh - thumbHeight) * topPos.float32 / float32(max(1, view.len - lyListRows))
    fillRect(x + w - 3, ty, 2, thumbHeight, cDimmer)

proc drawIntel(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cPanel)
  panelTitle(x, y0, w, "INTEL", false)
  if selPos >= view.len:
    text(x + cw, y0 + rh * 2, "no story selected", cDimmer)
    return
  let storyIndex = view[selPos]
  let story = addr stories[storyIndex]
  let f = addr feeds[story.feed]
  let cols = int(w / cw) - 2
  let bottom = y0 + h
  var y = y0 + rh * 1.5
  let tx = x + (if denseLight: cw * 2 else: cw)
  for line in wrap(story.title, cols):
    if y + rh > bottom: break
    text(tx, y, line, cBright, true)
    y += rh
  y += rh * 0.4
  proc kv(k, v: string, c: Color) =
    if y + rh > bottom: return
    text(tx, y, k, cDimmer, true)
    text(tx + cw * 6, y, v.fit(cols - 6), c)
    y += rh
  let age = max(0'i64, nowUnix() - story.t)
  kv("SRC", f.name & "  [" & f.cat & "]", col(f.color))
  kv("TIME", fromUnix(story.t).local.format("yyyy-MM-dd HH:mm") & "  (" & ageStr(age) & " ago)", heat(age))
  kv("LINK", hostOf(story.link) & story.link[min(story.link.len, story.link.find("://") + 3 + hostOf(story.link).len) .. ^1], cDim)
  if story.cover >= 2: kv("COVER", $story.cover & " sources", if story.cover >= 3: cHot else: cWarn)
  let hit = watchHit(story.title)
  if hit.len > 0: kv("WATCH", hit, cHot)
  if story.aiDone and story.score > 0:
    let effective = effInt(story[], nowUnix())
    kv("AI", $clamp(int(round(aiScore(story[]))), 1, 10) & "/10  eff " & $effective & "  " & story.cat & "  " & ContentTypes[story.ctype] &
       (if story.timeless: "  timeless" else: ""), if effective >= 8: cHot else: cText)
    if story.hero.len > 0:
      var first = true
      for line in wrap(story.hero, cols - 6):
        kv(if first: "HEAD" else: "", line, cBright)
        first = false
    if story.aiSum.len > 0:
      var first = true
      for line in wrap(story.aiSum, cols - 6):
        kv(if first: "SUM" else: "", line, cText)
        first = false
  y += rh * 0.4
  # reserve bottom block: related + activity
  if relFor != story.id:
    relCache.setLen 0                       # computed once the cursor rests (timer 2)
    setTimer(2, 120)
  let relRows = relCache.len
  let reserve = rh * float32(relRows + (if relRows > 0: 2 else: 0) + 5)
  hline(tx, y, w - cw * 2, cLine)
  y += rh * 0.3
  text(tx, y, "SUMMARY", cDimmer, true)
  y += rh
  if story.summary.len == 0:
    text(tx, y, "(no summary)", cDimmer)
  else:
    for line in wrap(story.summary, cols):
      if y + rh > bottom - reserve: break
      text(tx, y, line, cText)
      y += rh
  var barY = bottom - reserve
  hline(tx, barY, w - cw * 2, cLine)
  if relRows > 0:
    barY += rh * 0.3
    text(tx, barY, "ALSO COVERED BY", cDimmer, true)
    barY += rh
    for relatedIndex in relCache:
      let related = addr stories[relatedIndex]
      text(tx, barY, feeds[related.feed].name.fit(10), col(feeds[related.feed].color))
      text(tx + cw * 11, barY, related.title.fit(cols - 11), cDim)
      barY += rh
    barY += rh * 0.3
  text(tx, barY, "24H  " & f.name.fit(cols - 6), cDimmer, true)
  sparkBars(tx, barY + rh + 2, w - cw * 2, rh * 2.2, f.spark, col(f.color))

const HelpLines = [
  "NAVIGATION", "  j k / arrows     move          gg G / Home End   first / last",
  "  Ctrl-d Ctrl-u    half page     5j  12G           counted moves",
  "  h l / Tab        focus sources <-> stories",
  "  n N              next / prev unread",
  "", "ACTIONS",
  "  Enter / o        open in browser (marks read)",
  "  m / Space        toggle read   M  mark all in view read",
  "  s                star          S  starred view",
  "  b                read later    B  later view",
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
  "  :font [name] N   :dense normal|light   :theme [name]   :interval S   :read   :refresh   :q",
  "  :daemon remote <url> <token> [insecure] | local | never | test",
  "  :ai on|off | key <k> | model <m> | url <u> | api <style>",
  "  :ai min 0-10 | rerate | status",
  "  :ignore [word | /regex/]   :unignore ...   (matching headlines are hidden)",
  "", "  Esc closes this help"]

proc drawHelp(w, h: float32) =
  var cols = 0                                   # as wide as the longest line plus a margin on both sides
  for line in HelpLines: cols = max(cols, line.runeLen)
  cols = min(cols + 3, max(20, int(w / cw)))
  let rows = HelpLines.len + 2
  let barWidth = cw * float32(cols)
  let barHeight = rh * float32(rows)
  let x = max(0'f32, (w - barWidth) / 2)
  let y = max(0'f32, (h - barHeight) / 2)
  fillRect(x - 2, y - 2, barWidth + 4, barHeight + 4, cAccent)
  fillRect(x, y, barWidth, barHeight, cBar)
  for i, line in HelpLines:
    let head = line.len > 0 and line[0] != ' '
    text(x + cw, y + rh * float32(i + 1), line, if head: cAccent else: cText, head)

proc drawTooltip(w, h: float32) =
  ## summary of the hovered headline, in the style of the help box
  let p = topPos + tipRow
  if p < 0 or p >= view.len: return
  let story = addr stories[view[p]]
  let body = if story.summary.len > 0: story.summary else: story.aiSum
  if body.len == 0: return
  let cols = max(10, min(60, int(w / cw) - 4))
  var lines = wrap(body, cols)
  if lines.len > 8:
    lines.setLen 8
    lines[7] = lines[7].fit(cols - 1) & "…"
  var longest = 0
  for line in lines: longest = max(longest, line.runeLen)
  let bw = cw * float32(longest + 2)
  let bh = rh * float32(lines.len + 1)
  var x = hoverX + cw * 2
  var y = hoverY + rh * 1.5
  if x + bw > w: x = max(0'f32, w - bw)
  if y + bh > h: y = max(0'f32, hoverY - bh - rh * 0.5)
  fillRect(x - 2, y - 2, bw + 4, bh + 4, cAccent)
  fillRect(x, y, bw, bh, cBar)
  for i, line in lines:
    text(x + cw, y + rh * (float32(i) + 0.5), line, cText)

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
      let (aiText, bad) = aiStatus()
      let leftEnd = x + cw * float32((if msg.len > 0: msg else: "? help   j/k move   Enter open   / search   : command   r refresh").runeLen + 2)
      if aiText.len > 0 and leftEnd < w - cw * float32(aiText.runeLen + 1):     # dropped when the window is too narrow
        textR(w - cw, y, aiText, if bad or aiBusy: cWarn else: cDim)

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
    let milliseconds = (epochTime() - t0) * 1000
    inc frames
    frameLog.add milliseconds

proc renderInner() =
  if not gfxHasTarget():
    if not gfxEnsureTarget(): return
  if timing and not timed: mark("target-ready")
  let (w, h) = clientSize()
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
  elif tipRow >= 0: drawTooltip(w, h)
  let started = epochTime()
  if not gfxEnd():
    gfxDropTarget()
    invalidate()
  if timing: presentMsSum += (epochTime() - started) * 1000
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
  let minute = int(now div 60)
  if minute != lastMinute:
    lastMinute = minute
    recompute()
    invalidate()

proc rowAt(y: float32): int = int((y - lyListY) / rh)

# ---------------------------------------------------------------- entry points for the platform's window loop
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


proc appInit*() =
  ## Everything before the window exists: config, cache, model. The platform has already called `mark("main")`.
  cfgDir = initConfigDir()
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
    of "--gpu": preferGpu()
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

proc appFont*(dpi: float32): (string, float32) =
  ## Font name and pixel size for the first gfxInit at the window's DPI scale.
  dpiScale = dpi
  (fontPref, float32(fontPt) * dpiScale)

proc appSetDpi*(scale: float32) =
  dpiScale = scale
  applyFont()

proc appShown*() =
  ## The window is visible: start the workers, the minute timer and the feed link.
  if timing:
    mark("shown")
    writeFile(cfgDir / "timing.txt", marks)
  for k in 0 ..< Workers: createThread(threads[k], workerMain, k)
  setTimer(1, 30000)
  if noNet:
    refreshAll()
  else:
    # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own
    # fetching when there is no daemon
    startLink(LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: cfgDir, intervalMinutes: max(1, interval div 60), maxAgeDays: 0,
                         setting: (if feedDaemonOff: dsNever elif daemonUrl.len > 0: dsRemote else: dsAuto),
                         remoteUrl: daemonUrl, remoteToken: daemonToken, remoteInsecure: daemonInsecure,
                         remoteCall: remoteCall, feeds: toEntries(feeds), notify: uiNotify, msg: uint32(umFeedLink)))

proc appRender*() = render()

proc appKey*(key: Key, letter: char = '\0'): bool =
  tipRow = -1                    # the list may scroll under a keyboard move
  onKeyDown(key, letter)

proc appChar*(ch: int) =
  ## A typed character (Esc = 27, Enter = 13, Backspace = 8 included).
  if showHelp:
    if ch == 27 or ch == ord('q') or ch == ord('?'):
      showHelp = false
      invalidate()
    return
  if mode != mNormal: inputChar(ch)
  elif ch >= 32 and not ctrlDown(): normalChar(ch)

proc appUiMsg*(message: UiMsg) =
  case message
  of umResults: onResults()
  of umAiDone: onAiDone()
  of umFeedLink: onFeedLink()
  of umDaemonTest:
    let (ok, t) = testChan.tryRecv()
    if ok:
      msg = t
      invalidate()

proc appTimer*(id: int) =
  case id
  of 3:
    killTimer(3)
    var busy = false
    for f in feeds:
      if f.status == fsLoading: busy = true
    if not busy: trimMemory()
  of 2:
    killTimer(2)
    if selPos < view.len:
      relFor = stories[view[selPos]].id
      relCache = related(stories, view[selPos])
      invalidate()
  of 4:                                  # the mouse rested on a row: show its summary
    killTimer(4)
    if hoverRow >= 0:
      tipRow = hoverRow
      invalidate()
  else: onTick()

proc hideTip() =
  killTimer(4)
  if tipRow != -1:
    tipRow = -1
    invalidate()

proc appWheel*(up: int, ctrl: bool, mx: float32) =
  ## `up`: notches, positive = away from the user.
  hideTip()
  if ctrl:      # Ctrl + wheel = zoom
    fontPt = clamp(fontPt + (if up > 0: 1 else: -1), 8, 40)
    applyFont()
  else:
    focus = if mx < lyNavW: 0 else: 1
    moveSel(-up * 3)
  invalidate()

proc appMouseMove*(mx, my: float32) =
  let row = if mx >= lyCenX and mx < lyCenX + lyCenW and my >= lyListY and
               topPos + rowAt(my) < view.len: rowAt(my) else: -1
  hoverX = mx; hoverY = my
  if row != hoverRow:
    hoverRow = row
    invalidate()
  hideTip()                                     # moving hides it; it returns after the mouse rests
  if row >= 0: setTimer(4, 500)

proc appMouseLeave*() =
  hideTip()
  if hoverRow != -1:
    hoverRow = -1
    invalidate()

proc appClick*(mx, my: float32, double: bool) =
  hideTip()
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
          if double: openSel()
    invalidate()

proc appShutdown*() =
  ## The window is closing.
  killTimer(1)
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
