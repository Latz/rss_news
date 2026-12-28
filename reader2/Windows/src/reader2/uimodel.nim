## Stories, texts and pictures of the main window: the source tree, the story list, the selection and what is loaded.
import std/[times, unicode, sets, tables, strutils, os, algorithm]
import winim/lean
import glassui/[glassdialog, imguilite]
import store/store, queries/queries, fulltext, grid
import textloader, imageloader, settings, uistate

proc buildTree*(r: Reader, folders: seq[FolderInfo]) =
  ## Folders always open, feeds below their folder; walked with a stack, so the depth is unlimited.
  var subfolders = initTable[int64, seq[int]]()
  for i, f in folders: subfolders.mgetOrPut(f.parent, @[]).add i
  var feedsIn = initTable[int64, seq[int]]()
  for i, f in r.feeds: feedsIn.mgetOrPut(f.folderId, @[]).add i
  r.tree = @[]
  var stack: seq[tuple[folder: bool, index, depth: int]]
  proc pushLevel(parent: int64, depth: int) =
    for i in countdown(feedsIn.getOrDefault(parent).high, 0): stack.add (false, feedsIn[parent][i], depth)
    for i in countdown(subfolders.getOrDefault(parent).high, 0): stack.add (true, subfolders[parent][i], depth)
  pushLevel(0, 0)
  while stack.len > 0:
    let todo = stack.pop()
    if todo.folder:
      let f = folders[todo.index]
      r.tree.add TreeRow(isFolder: true, id: f.id, folderId: f.id, depth: todo.depth, label: f.name, unread: f.unread)
      if f.id notin r.collapsed: pushLevel(f.id, todo.depth + 1)
    else:
      let f = r.feeds[todo.index]
      r.tree.add TreeRow(id: f.id, folderId: f.folderId, depth: todo.depth, label: f.title, unread: f.unread, failed: f.error.len > 0)

proc reloadCounts*(r: Reader) =
  r.feeds = r.db.feedInfos()
  r.buildTree(r.db.folderInfos(r.feeds))
  if r.gridView: r.heat = r.db.heat(getTime().toUnix())

proc reload*(r: Reader) =
  ## Re-reads feeds and the story list; the selected story stays selected when it is still in the list.
  r.reloadCounts()
  r.cardPictures.clear(); r.cardUnknown.clear()   # a refresh may have brought feed pictures
  r.timingSince = -1
  let keep = if r.sel in 0 ..< r.shown.len: r.shown[r.sel].id else: 0
  let query = fromBuffer(r.search).strip()
  r.shown = if query.len > 0: r.db.storiesByIds(r.db.searchStories(query, 300))
            elif r.cellHour > 0: r.db.storiesByIds(r.db.cellIds(r.feedId, r.cellHour))
            else: r.db.stories(r.feedId, r.unreadOnly, folderId = r.folderId)
  r.sel = -1
  for i, s in r.shown:
    if s.id == keep: r.sel = i

proc logTiming*(r: Reader, line: string) =
  ## With the environment variable READER2_TIMING set: one line in timing.log next to the database (measurements).
  if existsEnv("READER2_TIMING"):
    try:
      let log = open(r.stateFile.parentDir / "timing.log", fmAppend)
      log.writeLine(now().format("yyyy-MM-dd HH:mm:ss") & "  " & line)
      log.close()
    except CatchableError: discard

proc request*(r: Reader, url: string, priority: int, thumbOnly: bool) =
  ## Asks the image loader for `url` once; asked again, it only moves up in the queue.
  let asked = url in r.imageRequested
  r.imageRequested.incl url
  queueImage(r.dialog.hwnd, url, priority, thumbOnly, onlyRaise = asked)

proc loadImages*(r: Reader, urls: seq[string], priority = ReadingPriority) =
  ## Queues the pictures not loaded yet (only while pictures are shown).
  if not r.look.showImages: return
  for url in urls:
    r.fullWanted.incl url
    if url notin r.textures and url notin r.noImage: r.request(url, priority, thumbOnly = false)

proc loadThumb*(r: Reader, url: string, priority: int) =
  ## A magazine thumbnail; 0 = in view, higher = further away. Dropped again when it scrolls far out (retainThumbs).
  r.thumbWanted.incl url
  if url notin r.thumbs and url notin r.noImage: r.request(url, priority, thumbOnly = true)

proc setImages*(r: Reader, urls: seq[string]) =
  ## The selected story's pictures.
  r.images = urls
  r.loadImages(urls)

proc wantsPageText*(r: Reader, feedText: string): bool =
  ## The article page is loaded for its text: switched on (tab Darstellung) and the feed carries only a teaser.
  r.look.pageText and (feedText.len < FeedFullChars or '\n' notin feedText)

proc needsPage(r: Reader, i: int, picturesKnown: bool): bool =
  ## False when the page has nothing left to give: its text and pictures are cached, or neither is wanted.
  let id = r.shown[i].id
  # a cached page is loaded again once when pictures are shown and its pictures were never collected
  if r.db.cachedText(id).found and (not r.look.showImages or picturesKnown): return false
  if r.look.showImages: return true
  let body = r.db.storyBody(id)
  r.wantsPageText(body.text) and (i == r.sel or body.text.len < FeedFullChars)

proc queue*(r: Reader, i: int, priority = ReadingPriority) =
  ## Loads a story's page (text and picture list) and its pictures ahead, so they are ready when it is shown.
  if i notin 0 ..< r.shown.len: return
  let id = r.shown[i].id
  let images = r.db.cachedImages(id)
  r.loadImages(images.urls, priority)
  if id in r.requested:
    queueText(r.dialog.hwnd, id, "", priority, onlyRaise = true)   # now selected / ahead: overtakes queued pages
  elif r.needsPage(i, images.known):
    r.requested.incl id
    queueText(r.dialog.hwnd, id, r.db.storyBody(id).url, priority)

proc picturesPending*(r: Reader): bool =
  if r.look.showImages:
    for url in r.images:
      if url in r.imageRequested: return true
    if r.images.len == 0 and r.feedPicture in r.imageRequested: return true   # the lead image (see drawRead)

proc upload(r: Reader, url: string, pixels: auto, isThumb: bool) =
  if pixels.data.len == 0: return
  var texture = createTexture(pixels)
  if texture.handle != nil and texture.width >= 80 and texture.height >= 50:
    if isThumb: r.thumbs[url] = texture else: r.textures[url] = texture
  else:
    texture.free()   # icons and spacers are no pictures
    r.noImage.incl url

proc takeImage(r: Reader, loaded: auto) =
  let url = loaded.url
  r.imageRequested.excl url
  if loaded.failed:
    r.noImage.incl url
    return
  r.upload(url, loaded.thumb, isThumb = true)
  r.upload(url, loaded.full, isThumb = false)
  # a size asked for while this one was loading: once more, now from the disk cache
  if url notin r.noImage:
    if url in r.fullWanted and url notin r.textures: r.request(url, ReadingPriority, thumbOnly = false)
    if url in r.thumbWanted and url notin r.thumbs: r.request(url, 0, thumbOnly = true)

proc trimThumbs(r: Reader) =
  if r.thumbs.len <= KeptThumbs: return
  var gone: seq[string]
  for url in r.thumbs.keys:
    if url notin r.thumbsDrawn: gone.add url
  for url in gone:
    r.thumbs[url].free(); r.thumbs.del url

proc trimTextures(r: Reader) =
  var bytes = 0
  for texture in r.textures.values: bytes += texture.width * texture.height * 4
  if bytes <= KeptTextureBytes: return
  var gone: seq[string]
  for url in r.textures.keys:
    if url notin r.images and url != r.feedPicture: gone.add url
  for url in gone:
    r.textures[url].free(); r.textures.del url

proc collectImages*(r: Reader) =
  ## Inside the frame: a texture belongs to the window's GPU device.
  ## The loader threads decoded the pictures already; here they are only uploaded, a few per frame.
  let (arrived, more) = pollImages(UploadsPerFrame)
  for loaded in arrived: r.takeImage(loaded)
  if more: discard InvalidateRect(r.dialog.hwnd, nil, FALSE)   # the next frame takes the rest
  r.trimThumbs()
  r.trimTextures()

proc select*(r: Reader, i: int) =
  if i notin 0 ..< r.shown.len: return
  r.sel = i
  let id = r.shown[i].id
  r.body = r.db.storyBody(id)
  let cached = r.db.cachedText(id)
  r.full = cached.text
  r.textState = if not cached.found and r.body.url.len > 0 and r.wantsPageText(r.body.text): tsLoading else: tsDone
  r.images = r.db.cachedImages(id).urls   # the page's pictures arrive with its text when it is not cached yet
  r.feedPicture = r.db.storyImageUrl(id)
  if r.feedPicture.len > 0: r.loadImages(@[r.feedPicture])
  r.selectedAt = epochTime()
  for k in 0 .. Prefetch: r.queue(i + k, priority = ReadingPriority + k)   # also loads the pictures, the selected story's first
  if not r.shown[i].read:
    r.db.setRead(id); r.shown[i].read = true   # stays in an unread-only list until the next reload
    r.reloadCounts()
  r.scrollSel = true; r.toTop = true

proc takeShareImage(r: Reader, done: auto) =
  ## A magazine card's share image ("" on failure too: not asked again).
  if done.error.len == 0: r.db.storeShareImage(done.id, done.headImage)   # kept: not asked again after a restart
  r.cardPictures[done.id] = done.headImage; r.cardUnknown.excl done.id
  r.logTiming("head job for story " & $done.id & " back: " & (if done.error.len > 0: done.error else: done.headImage))

proc takeText(r: Reader, done: auto) =
  if done.error.len == 0:
    r.db.storeText(done.id, done.text, done.images)
    r.cardPictures.del done.id; r.cardUnknown.excl done.id   # its thumbnail is looked up again: the feed's, else now the page's
    r.loadImages(done.images, ReadingPriority + Prefetch)   # a story loaded ahead: its pictures too
  else: r.requested.excl done.id   # errors are not cached: the next selection tries again
  if r.sel in 0 ..< r.shown.len and r.shown[r.sel].id == done.id:
    r.full = done.text; r.textState = tsDone
    r.images = done.images
    if done.error.len > 0: r.status = "Full text: " & done.error

proc collectTexts*(r: Reader) =
  for done in pollText():
    if done.head: r.takeShareImage(done)
    else: r.takeText(done)
