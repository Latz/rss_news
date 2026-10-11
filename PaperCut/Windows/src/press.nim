## The press: builds one edition on the worker thread (fetch -> editor -> enrich -> images -> disk).
import std/[os, tables, times]
import model, store, feed, editor, d2d, daemonfeed

proc logLine*(msg: string) =
  try:
    let p = dataDir() / "papercut.log"
    if fileExists(p) and getFileSize(p) > 200_000: removeFile p
    var f = open(p, fmAppend)
    f.writeLine now().format("yyyy-MM-dd HH:mm:ss"), "  ", msg
    f.close()
  except CatchableError: discard

proc editionIdFor*(d: DateTime, t: EditionType): string =
  case t
  of etMorning: d.format("yyyy-MM-dd") & "-morning"
  of etEvening: d.format("yyyy-MM-dd") & "-evening"
  of etSpecial: d.format("yyyy-MM-dd-HHmm") & "-special"

proc generate*(s: Settings, st: var State, id: string, typ: EditionType): bool =
  ## Returns true when an edition was written. Never raises.
  try:
    let now = getTime().toUnix
    logLine "generating " & id
    # 1. fetch feeds
    var items: seq[RawItem]
    var okFeeds = 0
    # the feeddaemon holds the feeds when it runs; without it (or without articles yet) PaperCut fetches itself
    let viaDaemon = daemonItems(s)
    if viaDaemon.items.len > 0:
      items = viaDaemon.items
      okFeeds = 1
      st.lastSource = DaemonLabel
      logLine "  feed source: daemon, " & $items.len & " items"
    else:
      st.lastSource = BuiltinLabel
      logLine "  feed source: own fetch (" & viaDaemon.reason & ")"
      for f in s.feeds:
        let r = httpGet(f.url, 12000, 3_000_000)
        if r.status == 200 and r.body.len > 0:
          let parsed = parseFeed(r.body, f.name, 30)
          logLine "  " & f.name & ": " & $parsed.len & " items"
          if parsed.len > 0: inc okFeeds
          items.add parsed
        else:
          logLine "  " & f.name & ": FAILED (status " & $r.status & ")"
    if okFeeds == 0: return false

    # 2. editor
    var cands = cluster(items, st.seen, now)
    if cands.len == 0:
      logLine "  nothing new"
      return false
    let picks = select(cands, s.maxArticles, now)

    # 3. enrich the stories that deserve full text / pictures
    var arts: seq[Article]
    for i, c in picks:
      var a = toArticle c
      let wantsPage = i < 16 and (a.fullContent.len < 900 or a.imageUrl.len == 0)
      if wantsPage:
        let r = httpGet(a.url, 9000, 2_500_000, "text/html, */*;q=0.5")
        if r.status == 200 and r.body.len > 0:
          let pg = extractPage(r.body, a.url)
          if pg.text.len > a.fullContent.len + 200: a.fullContent = pg.text
          if a.imageUrl.len == 0 and pg.ogImage.len > 0: a.imageUrl = pg.ogImage
          if a.teaser.len < 40 and pg.ogDesc.len > 0: a.teaser = pg.ogDesc
      arts.add a

    dropSharedParagraphs arts

    # 4. roles
    var (order, table) = assignRoles(arts, s.maxArticles)
    createDir editionDir id

    # 5. images for lead, features and the first secondaries (kept offline on disk)
    var imgCount = 0
    for aid in order:
      var a = table[aid]
      if a.imageUrl.len == 0 or a.role == roleBrief: continue
      if imgCount >= 7: break
      let r = httpGet(a.imageUrl, 10000, 6_000_000, "image/jpeg, image/png, image/gif;q=0.8")
      if r.status == 200 and r.body.len > 2000:
        let (w, h) = imageSize r.body
        if w >= 320 and h >= 180:
          writeFile imagePath(id, aid), r.body
          a.imageW = int32 w
          a.imageH = int32 h
          inc imgCount
      table[aid] = a

    let ed = Edition(id: id, editionType: typ, createdAt: now, order: order, articles: table)
    saveEdition ed
    for aid in order: st.seen[aid] = now
    var stale: seq[string]
    for k, v in st.seen:
      if now - v > 7 * 86400: stale.add k
    for k in stale: st.seen.del k
    pruneEditions s.keepEditions
    logLine "  edition " & id & " written: " & $order.len & " articles, " & $imgCount & " images"
    true
  except CatchableError as e:
    logLine "  generate failed: " & e.msg
    false
