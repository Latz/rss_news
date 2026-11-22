## The board's side of the feeddaemon link: what comes out of the daemon's feeds.db becomes Headlines for the
## existing merge pipeline (store.mergeNew), and the feed list travels both ways between feeds.json and the daemon.
## The fetching itself (daemon or feedcore) is chosen by feedlink; nothing here knows the pipe.
import std/[times, os, strutils, json]
import feedsdb, feedbackend, feedadapter, daemonclient
import feedremote
export feedremote.remoteCall, feedremote.checkRemote
import ./[model, config, i18n]

const DaemonAppId* = "newsboard"

proc daemonDbPath*(): string = dataDir() / "feeds.db"

proc toHeadline*(article: DbArticle): Headline =
  Headline(title: article.title, link: article.url, summary: article.summary, imageUrl: article.imageUrl, body: article.content,
           feedTitle: article.feedTitle, author: article.author, published: article.publishedRfc822,
           publishedTime: fromUnix(article.publishedAt), guid: article.guid, feedUrl: article.feedUrl,
           category: feedCategory(article.categories))

proc readDaemonArticles*(afterRowid: int64, path = daemonDbPath()): tuple[headlines: seq[Headline], lastRowid: int64] =
  ## Everything the daemon delivered after `afterRowid`; the caller merges (duplicates are dropped there by key).
  let (rows, last) = drainDaemonRows(path, afterRowid)
  result.lastRowid = last
  for row in rows: result.headlines.add row.toHeadline()

proc toEntries*(cfg: FeedsConfig): seq[FeedEntry] =
  for feed in cfg.feeds: result.add FeedEntry(url: feed.url, name: feed.name, enabled: feed.enabled)

proc adoptDaemonFeeds*(cfg: var FeedsConfig, list: seq[FeedEntry]): bool =
  ## The daemon's list is authoritative in daemon mode: feeds it holds that feeds.json lacks are added, enabled
  ## feeds it no longer holds are switched off (a feed the reader disabled stays as it is). True if anything changed.
  adoptFeedList(cfg.feeds, list,
    urlOf = proc (feed: FeedDef): string = feed.url,
    isEnabled = proc (feed: FeedDef): bool = feed.enabled,
    setEnabled = proc (feed: var FeedDef, enabled: bool) = feed.enabled = enabled,
    make = proc (url, name: string): FeedDef = FeedDef(url: url, name: name, enabled: true),
    fillName = proc (feed: var FeedDef, name: string): bool =
      if feed.name.len == 0: feed.name = name; true else: false)

proc localizeFeedText*(text: string): string =
  ## The feed-source line comes from the shared feeddaemonclient, which writes English. Its known phrases are
  ## replaced by their translations; a reason inside parentheses and unknown parts stay as they are.
  result = text
  for (german, translated) in [
      ("Feed daemon no longer reachable – built-in fetching active", tr("Feed daemon no longer reachable – built-in fetching active")),
      ("Feed daemon found – switching to the feed daemon", tr("Feed daemon found – switching to the feed daemon")),
      ("Built-in fetching", tr("Built-in fetching")), ("Feed daemon active", tr("Feed daemon active")),
      (" · waiting for sign-in", " · " & tr("waiting for sign-in")), (" · last fetch ", " · " & tr("last fetch") & " "),
      (" feeds · ", " " & tr("feeds") & " · "), (" unacknowledged", " " & tr("unacknowledged")), ("none yet", tr("none yet")),
      ("daemon switched off", tr("daemon switched off")), ("daemon not found", tr("daemon not found")),
      ("External feed daemon active", tr("External feed daemon active"))]:
    result = result.replace(german, translated)

proc feedLines*(info: seq[FeedInfo]): seq[string] =
  ## The daemon's view of each feed, for the debug report.
  for i in info:
    var line = "  " & (if i.disabled: "[ ] " else: "[x] ") & (if i.name.len > 0: i.name else: i.url)
    line.add "\n      " & trf("last fetch: {0}, articles at the daemon: {1}",
                              (if i.lastFetch.len > 0: formatLastRun(i.lastFetch) else: tr("none yet")), i.articles)
    if i.hasState:
      line.add ", " & trf("HTTP {0}, consecutive errors: {1}", i.httpStatus, i.consecutiveErrors)
      if i.disabled: line.add ", " & tr("DISABLED AUTOMATICALLY")
    result.add line
