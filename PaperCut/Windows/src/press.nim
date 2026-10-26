## The press: builds one edition on the worker thread (fetch -> editor -> enrich -> images -> disk).
import std/[os, tables, times]
import model, store, feed, editor, d2d, daemonfeed

proc logLine*(msg: string) =
  try:
    let path = dataDir() / "papercut.log"
    if fileExists(path) and getFileSize(path) > 200_000: removeFile path
    var feed = open(path, fmAppend)
    feed.writeLine now().format("yyyy-MM-dd HH:mm:ss"), "  ", msg
    feed.close()
  except CatchableError: discard

proc editionIdFor*(date: DateTime, editionType: EditionType): string =
  case editionType
  of etMorning: date.format("yyyy-MM-dd") & "-morning"
  of etEvening: date.format("yyyy-MM-dd") & "-evening"
  of etSpecial: date.format("yyyy-MM-dd-HHmm") & "-special"

proc generate*(settings: Settings, state: var State, id: string, typ: EditionType): bool =
  ## Returns true when an edition was written. Never raises.
  try:
    let now = getTime().toUnix
    logLine "generating " & id
    # 1. fetch feeds
    var items: seq[RawItem]
    var okFeeds = 0
    # the feeddaemon holds the feeds when it runs; without it (or without articles yet) PaperCut fetches itself
    let viaDaemon = daemonItems(settings)
    if viaDaemon.items.len > 0:
      items = viaDaemon.items
      okFeeds = 1
      state.lastSource = DaemonLabel
      logLine "  feed source: daemon, " & $items.len & " items"
    else:
      state.lastSource = BuiltinLabel
      logLine "  feed source: own fetch (" & viaDaemon.reason & ")"
      for feed in settings.feeds:
        let fetched = fetchFeed(feed.url, feed.name, 30)
        if fetched.status == 200 and fetched.items.len > 0:
          logLine "  " & feed.name & ": " & $fetched.items.len & " items"
          inc okFeeds
          items.add fetched.items
        else:
          logLine "  " & feed.name & ": FAILED (status " & $fetched.status & (if fetched.err.len > 0: ", " & fetched.err else: "") & ")"
    if okFeeds == 0: return false

    # 2. editor
    var cands = cluster(items, state.seen, now)
    if cands.len == 0:
      logLine "  nothing new"
      return false
    let picks = select(cands, settings.maxArticles, now)

    # 3. enrich the stories that deserve full text / pictures
    var arts: seq[Article]
    for i, pick in picks:
      var article = toArticle pick
      let wantsPage = i < 16 and (article.fullContent.len < 900 or article.imageUrl.len == 0)
      if wantsPage:
        let fetched = httpGet(article.url, 9000, 2_500_000, "text/html, */*;q=0.5")
        if fetched.status == 200 and fetched.body.len > 0:
          let page = extractPage(fetched.body, article.url)
          if page.text.len > article.fullContent.len + 200: article.fullContent = page.text
          if article.imageUrl.len == 0 and page.ogImage.len > 0: article.imageUrl = page.ogImage
          if article.teaser.len < 40 and page.ogDesc.len > 0: article.teaser = page.ogDesc
      arts.add article

    dropSharedParagraphs arts

    # 4. roles
    var (order, table) = assignRoles(arts, settings.maxArticles)
    createDir editionDir id

    # 5. images for lead, features and the first secondaries (kept offline on disk)
    var imgCount = 0
    for aid in order:
      var article = table[aid]
      if article.imageUrl.len == 0 or article.role == roleBrief: continue
      if imgCount >= 7: break
      let fetched = httpGet(article.imageUrl, 10000, 6_000_000, "image/jpeg, image/png, image/gif;q=0.8")
      if fetched.status == 200 and fetched.body.len > 2000:
        let (w, h) = imageSize fetched.body
        if w >= 320 and h >= 180:
          writeFile imagePath(id, aid), fetched.body
          article.imageW = int32 w
          article.imageH = int32 h
          inc imgCount
      table[aid] = article

    let edition = Edition(id: id, editionType: typ, createdAt: now, order: order, articles: table)
    saveEdition edition
    for aid in order: state.seen[aid] = now
    var stale: seq[string]
    for k, count in state.seen:
      if now - count > 7 * 86400: stale.add k
    for k in stale: state.seen.del k
    pruneEditions settings.keepEditions
    logLine "  edition " & id & " written: " & $order.len & " articles, " & $imgCount & " images"
    true
  except CatchableError as e:
    logLine "  generate failed: " & e.msg
    false
