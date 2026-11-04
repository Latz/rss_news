## The category tabs. Nothing here is edited by hand: the reader's preferred categories (settings)
## come first and always stay, the free places (at most MaxTabs in total) are filled with the categories
## of the recent articles: the AI's, or without the AI the feed's own <category> (config.feedCategory). The order of the automatic tabs is kept in
## categories.json so the tab bar does not jump around between runs.

import std/[json, os, tables, times, strutils, algorithm, sequtils]
import feedcore/atomicwrite
import ./config, ./model, ./dedup

const
  MinCategoryArticles* = 2   # a new automatic tab needs this many recent articles
  TabWindowHours* = 48       # "recent"

proc categoriesFile*(): string = dataDir() / "categories.json"

proc updateTabs*(preferred, order: seq[string], board: seq[Headline], now: Time = getTime(),
                 hidden: proc (headline: Headline): bool = nil): seq[string] =
  ## Tabs (without "Alle"): `preferred` first, then the automatic ones up to MaxTabs. Automatic tabs
  ## from the previous `order` keep their place while they still have an article in the window; new
  ## ones (>= MinCategoryArticles) are appended, most frequent first. `hidden` (excluded, dismissed) is applied to
  ## the leads, as selectView does: filtering the board beforehand would turn a hidden lead's copies into stories.
  for name in preferred:
    if result.len < MaxTabs and not result.anyIt(sameCategory(it, name)): result.add(name)
  var counts = initTable[string, int]()      # lower-cased name -> articles in the window
  var spelling = initTable[string, string]() # lower-cased name -> spelling of its newest article
  let cutoff = now.toUnix() - TabWindowHours * 3600
  let byKey = keyIndex(board)
  for index, headline in board:   # newest first: the first spelling seen is the newest one
    if headline.category.len == 0 or sameCategory(headline.category, FallbackCategory): continue
    # only what a tab can show: a folded copy is shown under its lead's category, an ad never
    if leadIndex(board, byKey, index) != index or headline.contentType == "sponsored": continue
    if hidden != nil and hidden(headline): continue
    if headline.displayTime().toUnix() < cutoff: continue
    let key = headline.category.toLowerAscii()
    counts[key] = counts.getOrDefault(key) + 1
    if not spelling.hasKey(key): spelling[key] = headline.category
  for name in order:
    let key = name.toLowerAscii()
    if result.len < MaxTabs and counts.getOrDefault(key) >= 1 and not result.anyIt(sameCategory(it, name)):
      result.add(spelling[key])
  var fresh: seq[(int, string)]
  for key, count in counts:
    if count >= MinCategoryArticles and not result.anyIt(sameCategory(it, key)): fresh.add((count, spelling[key]))
  fresh.sort(proc(first, second: (int, string)): int =
    if first[0] != second[0]: cmp(second[0], first[0]) else: cmp(first[1], second[1]))
  for (_, name) in fresh:
    if result.len < MaxTabs: result.add(name)

proc automaticTabs*(tabs, preferred: seq[string]): seq[string] =
  ## The part of `tabs` the AI chose (what categories.json remembers).
  for tab in tabs:
    if not preferred.anyIt(sameCategory(it, tab)): result.add(tab)

proc loadTabs*(path: string = categoriesFile()): seq[string] =
  if not fileExists(path): return @[]
  try:
    let root = parseJson(readFile(path))
    for item in root{"order"}.getElems():
      if item.kind == JString and item.str.len > 0: result.add(item.str)
  except CatchableError:
    result = @[]

proc saveTabs*(order: seq[string], path: string = categoriesFile()) =
  createDir(path.parentDir)
  writeFileAtomic(path, (%*{"order": order}).pretty)
