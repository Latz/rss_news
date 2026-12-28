## Layout Magazin: the STORIES column as cards with thumbnails.
import std/[times, unicode, sets, tables, strutils]
import glassui/[glassdialog, imguilite]
import feedcore/htmlsanitize
import store/store, queries/queries, fulltext
import textloader, imageloader, uistate, uimodel

proc cardPicture(r: Reader, id: int64): tuple[url: string, known: bool] =
  ## Magazine thumbnail: the feed's own picture of the story, else the article's first picture once its page was
  ## loaded, else the page's share image once its start was loaded. known = false: none of these yet.
  if id in r.cardPictures: return (r.cardPictures[id], true)
  if id in r.cardUnknown: return ("", false)
  var url = r.db.storyThumbUrl(id)   # the feed's smaller variant when it offers one
  if url.len == 0:
    let cached = r.db.cachedImages(id)
    if cached.known:
      if cached.urls.len > 0: url = cached.urls[0]
    else:
      let share = r.db.cachedShareImage(id)   # the page's share image (magazine head job)
      if not share.known:
        r.cardUnknown.incl id
        return ("", false)
      url = share.url
  r.cardPictures[id] = url
  (url, true)

proc teaser(r: Reader, id: int64): string =
  if id notin r.teasers:
    r.teasers[id] = strutils.splitWhitespace(cutUtf8(r.db.storyBody(id).text, 600)).join(" ")
  r.teasers[id]

type Sight = object
  ## What one frame of the magazine saw: the cards in view and what they still wait for.
  first, last: int                  # indices into shown; first = -1: no card in view
  waiting: int                      # cards in view whose thumbnail is still to come (READER2_TIMING)
  wanted: HashSet[string]           # thumbnails to keep in the queue
  wantedPages: HashSet[int64]

proc askHead(r: Reader, id: int64, feedTitle: string) =
  ## No feed picture: the start of the story's page tells the share image.
  if id in r.headRequested: return
  r.headRequested.incl id
  r.logTiming("head job for story " & $id & " (" & feedTitle & ")")
  queueText(r.dialog.hwnd, id, r.db.storyBody(id).url, 0, droppable = true, head = true)

proc cardThumb(r: Reader, i: int, y: float32, sight: var Sight) =
  let id = r.shown[i].id
  let (picture, known) = r.cardPicture(id)
  if not known:
    inc sight.waiting
    r.askHead(id, r.shown[i].feedTitle)
    sight.wantedPages.incl id
  if picture.len == 0: return
  sight.wanted.incl picture
  cursor(14, y + 6)
  if picture in r.thumbs:
    r.thumbs[picture].imageCover(px(ThumbW), px(ThumbH)); r.thumbsDrawn.incl picture
  else:
    rect(px(ThumbW), px(ThumbH), 0x7A828C, 0.08)   # its place is kept while it loads, so nothing moves
    if picture notin r.noImage: inc sight.waiting
    r.loadThumb(picture, 0)

proc cardText(r: Reader, i: int, tx, y, w: float32) =
  let s = r.shown[i]
  let textW = max(w - 20 - tx - 10, 60)
  let perLine = max(int(textW / px(7.5)), 10)
  cursor(tx, y + px(4)); textColored(age(s.published), ageColor(s.published))
  cursor(tx + px(40), y + px(5)); help(cut(s.feedTitle, 40))
  cursor(tx, y + px(24))
  let title = cut((if s.starred: "* " else: "") & s.title, perLine * 2)
  if s.read: textMutedWrapped(title, textW) else: textWrapped(title, textW)
  let titleH = textHeight(title, textW)
  if titleH < px(40):   # room for the start of the text below a one-line title
    cursor(tx, y + px(28) + titleH); help(cut(r.teaser(s.id), perLine * 2), textW)
  if i < r.shown.high:
    cursor(12, y + px(CardH) - 2); rect(w - 36, 1, 0x7A828C, 0.25)

proc card(r: Reader, i: int, w: float32, sight: var Sight): bool =
  ## One card; true = clicked.
  let y = 4 + float32(i) * px(CardH)
  cursor(4, y)
  result = selectable("##m" & $r.shown[i].id, w - 20, px(CardH) - 4)
  if i == r.sel:
    cursor(4, y); rect(3, px(CardH) - 4, HeatRgb)
    if r.scrollSel: ensureVisible()
  if not itemVisible(): return   # out of view: nothing to draw or load
  if sight.first < 0: sight.first = i
  sight.last = i
  var tx = 14'f32
  if r.look.showImages:
    r.cardThumb(i, y, sight)
    tx = 14 + px(ThumbW) + 12   # with or without a picture: all titles start in one column
  r.cardText(i, tx, y, w)

proc loadNearby(r: Reader, sight: var Sight) =
  ## Thumbnails one screen above and below the cards in view, nearer first; no page loads for these.
  if sight.first < 0: return
  let screen = sight.last - sight.first + 1
  for j in max(sight.first - screen, 0) .. min(sight.last + screen, r.shown.high):
    if j in sight.first .. sight.last: continue
    let picture = r.cardPicture(r.shown[j].id).url
    if picture.len > 0:
      sight.wanted.incl picture
      r.loadThumb(picture, 1 + (if j < sight.first: sight.first - j else: j - sight.last))

proc loadAround(r: Reader, sight: var Sight) =
  ## Loads the neighbouring thumbnails; what is further away leaves the queue.
  r.loadNearby(sight)
  for url in retainThumbs(sight.wanted): r.imageRequested.excl url   # scrolled far away: not loaded after all
  for id in retainPages(sight.wantedPages): r.headRequested.excl id

proc reportTiming(r: Reader, sight: Sight) =
  if r.timingSince <= 0 or sight.waiting != 0 or sight.first < 0: return
  r.logTiming("magazine: " & $(sight.last - sight.first + 1) & " cards in view complete after " &
              $int((epochTime() - r.timingSince) * 1000) & " ms")
  r.timingSince = 0

proc drawMagazine*(r: Reader, x, w, h: float32) =
  ## Layout Magazin: one card per story with thumbnail, age, source, title and the start of the feed text.
  ## Thumbnails: the feed's own picture (smaller variant when offered), else the article's first one when its page was
  ## loaded already, else the page's share image (only the start of the page is loaded, for the cards in view).
  ## Known thumbnails are also loaded one screen above and below; those further away leave the queue.
  var pick = -1
  var sight = Sight(first: -1, last: -1)
  if r.timingSince < 0: r.timingSince = epochTime()
  r.thumbsDrawn.clear()
  if beginList("##magazine", x, ColumnsY, w, h):
    for i in 0 ..< r.shown.len:
      if r.card(i, w, sight): pick = i
    if r.shown.len == 0:
      cursor(10, 6); textMuted("Nothing to show.")
  endCard()
  if r.look.showImages:
    r.loadAround(sight)
    r.reportTiming(sight)
  r.scrollSel = false
  if pick >= 0: r.select(pick)
