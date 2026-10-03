## Pure view logic (no Win32): which article is the hero, which fill the
## compact rows, the window regions, hit-testing and relative timestamps.

import std/[times, algorithm, strutils, unicode, tables]
import ../model, ../config, ../dedup

type
  Box* = object
    x*, y*, w*, h*: float32

  ClusterInfo* = object
    ## Everything the UI needs about a story: the lead article plus the other
    ## articles of the same story that were folded into it.
    members*: int         # articles in the story, lead included
    others*: seq[string]  # distinct source names besides the lead's own
    effScore*: int        # AI score, +1 per extra source (max +2), capped at 10
    latest*: Time         # newest member's time -- what the story is sorted by

  View* = object
    hero*: int            # board index, -1 if the tab has no articles
    rows*: seq[int]       # board indices, newest first
    info*: Table[int, ClusterInfo]  # for the hero and the rows (keyed by board index)
    hidden*: int          # rated stories below the minimum score, not shown

  Regions* = object
    tabBar*, hero*, status*: Box
    rows*: seq[Box]
    closeBtn*, gearBtn*: Box

const
  Pad* = 16'f32
  TabBarH* = 44'f32
  StatusH* = 26'f32
  HeroH* = 184'f32
  MaxPerSource* = 2   # rows per feed before other feeds get a turn

proc contains*(r: Box, px, py: float32): bool =
  px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h

proc inTab(h: Headline, tab: string): bool =
  tab == AllTab or h.category == tab

proc selectView*(board: seq[Headline], tab: string, heroMaxAgeSecs, subRows: int,
                 now: Time = getTime(), minScore: int = 0): View =
  ## Folds articles of the same story (Headline.clusterOf) into their lead, then:
  ## hero = most important story (effective AI score, then recency) among those
  ## younger than heroMaxAgeSecs, else simply the newest; rows = the next newest.
  ## Rated stories below `minScore` are hidden (counted in `hidden`); unrated
  ## ones always show. Without AI scores this degrades to plain "newest first".
  result.hero = -1
  let byKey = keyIndex(board)
  template leadOf(i: int): int = leadIndex(board, byKey, i)
  var info = initTable[int, ClusterInfo]()
  for i, h in board:
    info[i] = ClusterInfo(members: 1, latest: h.displayTime())
  for i, h in board:
    let lead = leadOf(i)
    if lead == i: continue
    var li = info[lead]
    inc li.members
    if h.feedTitle.len > 0 and h.feedTitle != board[lead].feedTitle and h.feedTitle notin li.others:
      li.others.add(h.feedTitle)
    if h.displayTime() > li.latest: li.latest = h.displayTime()
    info[lead] = li
  for i, h in board:
    var li = info[i]
    li.effScore = if h.aiDone: min(10, h.score + min(li.others.len, 2)) else: h.score
    info[i] = li

  var idx: seq[int]
  for i, h in board:
    if leadOf(i) != i or not inTab(h, tab): continue
    if minScore > 0 and h.aiDone and info[i].effScore < minScore:
      inc result.hidden
      continue
    idx.add(i)
  idx.sort(proc(a, b: int): int = cmp(info[b].latest.toUnix(), info[a].latest.toUnix()))
  if idx.len == 0: return
  let cutoff = now - initDuration(seconds = heroMaxAgeSecs)
  var best = -1
  for i in idx: # newest-first, so ties on score keep the newer story
    if info[i].latest < cutoff: continue
    if best < 0 or info[i].effScore > info[best].effScore: best = i
  result.hero = if best >= 0: best else: idx[0]
  # Source diversity: one chatty feed must not fill every row. First pass allows
  # MaxPerSource rows per feed (the hero counts), then leftovers fill free slots.
  var perSource = initCountTable[string]()
  perSource.inc(board[result.hero].feedUrl)
  var skipped: seq[int]
  for i in idx:
    if i == result.hero: continue
    if result.rows.len >= subRows: break
    if perSource.getOrDefault(board[i].feedUrl) < MaxPerSource:
      perSource.inc(board[i].feedUrl)
      result.rows.add(i)
    else:
      skipped.add(i)
  for i in skipped:
    if result.rows.len >= subRows: break
    result.rows.add(i)
  result.rows.sort(proc(a, b: int): int = cmp(info[b].latest.toUnix(), info[a].latest.toUnix()))
  result.info = initTable[int, ClusterInfo]()
  result.info[result.hero] = info[result.hero]
  for i in result.rows: result.info[i] = info[i]

proc computeRegions*(w, h: float32, subRows: int): Regions =
  result.tabBar = Box(x: 0, y: 0, w: w, h: TabBarH)
  result.closeBtn = Box(x: w - TabBarH, y: 0, w: TabBarH, h: TabBarH)
  result.gearBtn = Box(x: w - 2 * TabBarH, y: 0, w: TabBarH, h: TabBarH)
  result.status = Box(x: 0, y: h - StatusH, w: w, h: StatusH)
  result.hero = Box(x: Pad, y: TabBarH + 8, w: w - 2 * Pad, h: HeroH)
  let top = result.hero.y + HeroH + 10
  let avail = result.status.y - 6 - top
  let rowH = max(24'f32, min(40'f32, avail / max(subRows, 1).float32))
  for i in 0 ..< subRows:
    result.rows.add(Box(x: Pad, y: top + i.float32 * rowH, w: w - 2 * Pad, h: rowH))

proc rowAt*(regions: Regions, px, py: float32): int =
  ## Index into `rows` under the point, or -1.
  for i, r in regions.rows:
    if r.contains(px, py): return i
  -1

proc relativeTime*(t, now: Time): string =
  ## Short German relative stamp: "gerade eben", "vor 5 Min", "vor 3 Std", "gestern", "12.03.".
  if t.toUnix() <= 0: return ""
  let secs = (now - t).inSeconds
  if secs < 0: return t.local().format("HH:mm")
  if secs < 60: "gerade eben"
  elif secs < 3600: "vor " & $(secs div 60) & " Min"
  elif secs < 86400: "vor " & $(secs div 3600) & " Std"
  elif secs < 2 * 86400: "gestern"
  else: t.local().format("dd.MM.")

proc tabNames*(categories: seq[string]): seq[string] =
  @[AllTab] & categories

proc clipTitle*(s: string, maxRunes: int): string =
  ## Cuts to `maxRunes` characters (on a rune boundary) with a trailing "…".
  let runes = s.strip().toRunes()
  if runes.len <= maxRunes: $runes else: $runes[0 ..< maxRunes] & "…"
