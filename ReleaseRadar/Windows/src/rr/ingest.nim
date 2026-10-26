## Where releases come from: the feed daemon's feeds.db (rows -> store) or ReleaseRadar's own fetch (feedcore).
## Both produce the same guid (feed guid, else link, else title), so switching between them never duplicates.
import std/[os, strutils, tables, times, sets]
import feedcore/[types, fetcher, statestore]
import feedadapter, feedbackend, feedsdb
import store

const DaemonAppId* = "releaseradar"

type
  FetchReport* = object
    added*, failed*, fetched*: int
    firstError*: string

# ---- feed daemon ----------------------------------------------------------------------------------------

proc toRaw*(row: DbArticle): RawItem =
  RawItem(guid: row.guid, title: row.title, link: row.url, published: if row.publishedAt > 0: row.publishedAt else: row.fetchedAt,
          body: if row.content.len > 0: row.content else: row.summary)

proc ingestDaemonRows*(db: Db, rows: seq[DbArticle]): int =
  ## Stores the rows per feed (an unknown feed becomes a tracked app); returns the number of new releases.
  var byFeed = initOrderedTable[string, tuple[title: string, items: seq[RawItem]]]()
  for row in rows:
    if row.url.len == 0 or row.title.len == 0 or row.feedUrl.len == 0: continue
    var entry = byFeed.getOrDefault(row.feedUrl)
    if entry.title.len == 0: entry.title = row.feedTitle
    entry.items.add toRaw(row)
    byFeed[row.feedUrl] = entry
  for url, entry in byFeed:
    result += storeItems(db, addApp(db, url, entry.title), entry.items)

proc feedEntries*(db: Db): seq[FeedEntry] =
  ## The tracked apps in the form the daemon link expects.
  for app in db.listApps:
    result.add FeedEntry(url: app.url, name: app.name, enabled: app.enabled)

proc adoptDaemonFeeds*(db: Db, list: seq[FeedEntry]): bool =
  ## In daemon mode the daemon's list is authoritative: feeds it holds are added, enabled feeds it dropped are
  ## switched off (never deleted: the releases stay). True if anything changed.
  var local = db.listApps
  let before = local
  result = adoptFeedList(local, list,
    urlOf = proc (app: App): string = app.url,
    isEnabled = proc (app: App): bool = app.enabled,
    setEnabled = proc (app: var App, enabled: bool) = app.enabled = enabled,
    make = proc (url, name: string): App = App(url: url, name: name, enabled: true),
    fillName = proc (app: var App, name: string): bool =
      if app.name.len == 0: app.name = displayName(app.url, name); true else: false)
  if not result: return
  for app in local:
    if app.id == 0:
      discard db.addApp(app.url, app.name)
    else:
      for oldApp in before:
        if oldApp.id == app.id and (oldApp.enabled != app.enabled or oldApp.name != app.name):
          db.setAppEnabled(app.id, app.enabled)
          discard db.addApp(app.url, app.name)

# ---- feeds.txt ------------------------------------------------------------------------------------------

proc feedsFilePath*(dir: string): string = dir / "feeds.txt"

const DefaultFeeds* = """# ReleaseRadar: one release feed per line, optionally followed by a name. Lines starting with # are ignored.
# GitHub releases:        https://github.com/<owner>/<repo>/releases.atom
# GitHub tags:            https://github.com/<owner>/<repo>/tags.atom
# GitLab tags:            https://gitlab.com/<group>/<project>/-/tags?format=atom
# WordPress plugin:       https://wordpress.org/plugins/rss/<plugin-slug>/   (or the plugin's changelog feed)
# Steam patch notes:      https://store.steampowered.com/feeds/news/app/<appid>/
https://github.com/nim-lang/Nim/releases.atom
https://github.com/microsoft/terminal/releases.atom
https://github.com/git-for-windows/git/releases.atom
https://github.com/rust-lang/rust/releases.atom
https://github.com/golang/go/tags.atom
https://github.com/python/cpython/tags.atom
https://github.com/nodejs/node/releases.atom
https://github.com/microsoft/vscode/releases.atom
https://github.com/VSCodium/vscodium/releases.atom
https://github.com/neovim/neovim/releases.atom
https://github.com/docker/compose/releases.atom
https://github.com/PowerShell/PowerShell/releases.atom
https://github.com/microsoft/winget-cli/releases.atom
https://github.com/notepad-plus-plus/notepad-plus-plus/releases.atom
https://github.com/torvalds/linux/tags.atom
https://github.com/ggerganov/llama.cpp/releases.atom
https://github.com/ollama/ollama/releases.atom
https://github.com/obsidianmd/obsidian-releases/releases.atom
"""

proc parseFeedsFile*(text: string): seq[tuple[url, name: string]] =
  for raw in text.splitLines:
    let line = raw.strip
    if line.len == 0 or line[0] == '#': continue
    let space = line.find({' ', '\t'})
    if space < 0: result.add (line, "")
    else: result.add (line[0 ..< space], line[space + 1 .. ^1].strip)

proc syncFeedsFile*(db: Db, path: string): int =
  ## Adds the feeds of feeds.txt that are not tracked yet (the file is created with examples on first run);
  ## returns how many were added. Removing a line does not drop an app: switch it off in the tray menu.
  if not fileExists(path):
    createDir(parentDir(path))
    writeFile(path, DefaultFeeds)
  for (url, name) in parseFeedsFile(readFile(path)):
    if not (url.startsWith("http://") or url.startsWith("https://")): continue
    let known = db.appId(url) != 0
    discard db.addApp(url, name)
    if not known: inc result

# ---- own fetch ------------------------------------------------------------------------------------------

const UserAgent = "ReleaseRadar/0.1"

proc toRawItems*(items: seq[types.FeedItem]): seq[RawItem] =
  for item in items:
    result.add RawItem(guid: item.guid, title: item.title, link: item.link,
                       body: if item.body.len > 0: item.body else: item.summary,
                       published: if item.publishedTime.toUnix > 0: item.publishedTime.toUnix else: 0)

const
  FetchWorkers = 6
  FeedStateFile* = "feedstate.json"   ## next to the store: ETag / Last-Modified / body hash per feed, so a poll of an unchanged feed costs no parse

proc fetchAll*(db: Db, timeoutMs = 15_000, stateFile = ""): FetchReport =
  ## Fetches every enabled app through feedcore's fetchAllAsync (parallel workers, a pause between requests to the
  ## same host, conditional GET, an unchanged body is not parsed again) and stores the results here, one after the
  ## other, on the calling thread with its own `db`. `stateFile` ("" = none) keeps the feeds' HTTP state between runs.
  var byUrl = initTable[string, App]()
  var urls, allUrls: seq[string]
  for app in db.listApps:
    allUrls.add app.url
    if not app.enabled: continue
    byUrl[app.url] = app
    urls.add app.url
  result.fetched = urls.len
  if urls.len == 0: return
  var states = if stateFile.len > 0: loadFeedStates(stateFile) else: initTable[string, FeedState]()
  for url in urls:
    # a feed whose releases are gone from the store must come back in full, not as "not modified"
    if byUrl[url].releases == 0 and states.hasKey(url):
      states[url].etag = ""
      states[url].lastModified = ""
      states[url].bodyHash = 0
  let timeoutSec = max(1, timeoutMs div 1000)
  let policy = FetchPolicy(timeoutSec: timeoutSec, maxItemsPerFeed: 0, maxAgeSeconds: 0, bypassSchedule: true,
                           bypassDisabled: true, notFoundThreshold: 3, baseIntervalSec: 900, userAgent: UserAgent,
                           proxy: "", maxWorkers: FetchWorkers, jitterPercent: 0)
  if not fetchAllAsync(urls, states, initHashSet[string](), policy):
    result.failed = 1
    result.firstError = "a fetch is already running"
    return
  var got: seq[FeedResult]
  let deadline = getTime() + initDuration(seconds = max(60, urls.len * timeoutSec))
  while true:
    let polled = pollResults()
    if polled.ready:
      got = polled.results
      break
    if getTime() > deadline:
      result.failed = urls.len
      result.firstError = "fetch did not finish in time"
      return
    sleep(50)
  for item in got:
    if not byUrl.hasKey(item.url): continue
    let app = byUrl[item.url]
    states[item.url] = item.newState
    try:
      if not item.ok:
        raise newException(IOError, if item.error.len > 0: item.error else: "not a feed")
      if item.items.len > 0:       # none: unchanged since the last poll (304 or identical body), the store has it
        if app.name.len == 0: discard db.addApp(app.url, item.items[0].feedTitle)
        result.added += storeItems(db, app.id, toRawItems(item.items))
    except CatchableError as e:
      inc result.failed
      if result.firstError.len == 0: result.firstError = app.appLabel & ": " & e.msg.splitLines()[0]
  if stateFile.len > 0:
    try: saveFeedStates(pruneFeedStates(states, allUrls), stateFile)
    except CatchableError: discard   # only a cache
