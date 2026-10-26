## The ticker's side of the feeddaemon link: rows of the daemon's feeds.db become feedcore FeedItems in the same
## per-feed cache (`lastGoodItems`) the own fetch fills, and the feed list travels both ways between config.json
## and the daemon. Which way fetches is decided by feedlink; nothing here talks to the pipe.
import std/[times, os, algorithm, tables, strutils]
import feedsdb, feedbackend, feedadapter
import feedcore/types as core
import ./config, ./i18n

const DaemonAppId* = "midashigawa"

proc daemonWorkDir*(): string = configFile().parentDir
proc daemonDbPath*(): string = daemonWorkDir() / "feeds.db"

proc toFeedItem*(article: DbArticle): core.FeedItem =
  core.FeedItem(title: article.title, link: article.url, summary: article.summary, body: article.content, imageUrl: article.imageUrl,
                feedTitle: article.feedTitle, published: article.publishedRfc822,
                publishedTime: fromUnix(article.publishedAt), guid: article.guid, feedUrl: article.feedUrl)

proc readDaemonRows*(afterRowid: int64, path = daemonDbPath()): tuple[rows: seq[DbArticle], lastRowid: int64] =
  drainDaemonRows(path, afterRowid)

proc mergeDaemonItems*(cache: var Table[string, seq[core.FeedItem]], rows: seq[DbArticle], maxPerFeed: int): int =
  ## Adds the rows to the per-feed cache (newest first, `maxPerFeed` kept, repeats by link dropped).
  ## Returns how many were new.
  var touched: seq[string]
  for row in rows:
    if row.url.len == 0 or row.title.len == 0: continue
    var items = cache.getOrDefault(row.feedUrl)
    var known = false
    for item in items:
      if item.link == row.url: known = true
    if known: continue
    items.add row.toFeedItem()
    cache[row.feedUrl] = items
    if row.feedUrl notin touched: touched.add row.feedUrl
    inc result
  for url in touched:
    var items = cache[url]
    items.sort(proc (left, right: core.FeedItem): int = cmp(right.publishedTime, left.publishedTime))
    if maxPerFeed > 0 and items.len > maxPerFeed: items.setLen(maxPerFeed)
    cache[url] = items

proc localizeFeedText*(text: string): string =
  ## The feed-source line and the notices come from the shared feeddaemonclient (English). Its known phrases
  ## are replaced by their translations; a reason inside parentheses and unknown parts stay as they are.
  result = text
  for (english, translated) in [
      ("Feed daemon no longer reachable – built-in fetching active", tr("Feed daemon no longer reachable – built-in fetching active")),
      ("Feed daemon found – switching to the feed daemon", tr("Feed daemon found – switching to the feed daemon")),
      ("Built-in fetching", tr("Built-in fetching")), ("Feed daemon active", tr("Feed daemon active")),
      (" · waiting for sign-in", " · " & tr("waiting for sign-in")), (" · last fetch ", " · " & tr("last fetch") & " "),
      (" feeds · ", " " & tr("feeds") & " · "), (" unacknowledged", " " & tr("unacknowledged")), ("none yet", tr("none yet")),
      ("daemon switched off", tr("daemon switched off")), ("daemon not found", tr("daemon not found")),
      ("daemon no longer reachable", tr("daemon no longer reachable"))]:
    result = result.replace(english, translated)

proc toEntries*(feeds: seq[FeedConfig]): seq[FeedEntry] =
  for feed in feeds: result.add FeedEntry(url: feed.url, name: feed.customName, enabled: feed.enabled)

proc adoptDaemonFeeds*(feeds: var seq[FeedConfig], list: seq[FeedEntry]): bool =
  ## The daemon's list is authoritative in daemon mode: feeds it holds that config.json lacks are added, enabled
  ## feeds it no longer holds are switched off. True if anything changed.
  adoptFeedList(feeds, list,
    urlOf = proc (feed: FeedConfig): string = feed.url,
    isEnabled = proc (feed: FeedConfig): bool = feed.enabled,
    setEnabled = proc (feed: var FeedConfig, enabled: bool) = feed.enabled = enabled,
    make = proc (url, name: string): FeedConfig = newFeed(url, name))

proc statusText*(i: FeedInfo): string =
  ## The feed manager's Status column in daemon mode.
  if i.hasState and i.disabled: "disabled"
  elif i.hasState and i.consecutiveErrors > 0: "HTTP " & $i.httpStatus & " (" & $i.consecutiveErrors & " errors)"
  elif i.lastFetch.len == 0: "waiting"
  else: "OK"

proc applyInfo*(feeds: var seq[FeedConfig], info: seq[FeedInfo]): bool =
  for i in info:
    for feed in feeds.mitems:
      if feed.url == i.url and feed.lastStatus != i.statusText:
        feed.lastStatus = i.statusText
        result = true

proc debugLines*(i: FeedInfo): string =
  ## Per-feed lines of the debug window in daemon mode.
  result = "  " & trf("daemon: last fetch {0}, articles at the daemon: {1}",
                  (if i.lastFetch.len > 0: formatLastRun(i.lastFetch) else: tr("never")), i.articles) & "\r\n"
  if i.hasState:
    result.add "  " & trf("status: {0}  consecutive errors: {1}", i.httpStatus, i.consecutiveErrors) &
               (if i.disabled: "  [" & tr("DISABLED") & "]" else: "") & "\r\n"
