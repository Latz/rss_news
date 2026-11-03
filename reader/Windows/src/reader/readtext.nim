## The READ pane's content: the selected story, its full text from the text loader, the wrapped lines.
import std/[strutils, times, sets]
from feedcore/htmlsanitize import cutUtf8
import queries, fulltext
import ../../../../reader2/Windows/src/reader2/textloader
import ../../../../SignalGrid/Windows/src/gfx
from ../../../../SignalGrid/common/src/types import fit, wrap
import win
import state, model

proc queuePage*(i, priority: int) =
  ## Loads a story's page in the background, so its text is ready when it is shown.
  if i notin 0 ..< view.len: return
  let id = view[i].id
  if id in requested:
    queueText(hwnd, id, "", priority, onlyRaise = true)   # now selected / ahead: overtakes queued pages
    return
  if db.cachedText(id).found: return
  let b = db.storyBody(id)
  if b.url.len == 0 or not wantsPage(b.text): return
  requested.incl id
  queueText(hwnd, id, b.url, priority)

proc syncRead*() =
  ## The READ pane follows the selected story; shown in READ counts as read.
  if selPos >= view.len:
    readFor = 0
    return
  if view[selPos].id == readFor: return
  readRow = view[selPos]
  readFor = readRow.id
  readTop = 0
  readKey = ""
  body = db.storyBody(readFor)
  let cached = db.cachedText(readFor)
  full = cached.text
  loading = not cached.found and body.url.len > 0 and wantsPage(body.text)
  for k in 0 .. Prefetch: queuePage(selPos + k, ReadingPriority + k)
  if showRead and picked: markRead(selPos, true)
  picked = false

proc collectTexts*() =
  for done in pollText():
    if done.head: continue
    if done.error.len == 0: db.storeText(done.id, done.text, done.images)
    else: requested.excl done.id   # errors are not cached: the next selection tries again
    if done.id == readFor:
      full = done.text
      loading = false
      if done.error.len > 0: msg = "full text: " & done.error

proc readContent*(): string =
  ## The longer of feed and page text; the feed's alone when it is complete or page text is off.
  if wantsPage(body.text) and full.len > body.text.len: full else: body.text

proc buildReadLines*(cols: int) =
  readWrapped.setLen 0
  proc push(key, value: string, c: Color, bold = false) = readWrapped.add RLine(key: key, text: value, color: c, bold: bold)
  for line in wrap(body.title, cols): push("", line, cBright, true)
  push("", "", cText)
  let age = max(0'i64, nowUnix() - readRow.published)
  if body.author.len > 0: push("BY", body.author, cText)
  let ago = if age < 60: "just now" else: ageStr(age) & " ago"   # ageStr says "now" below a minute
  push("TIME", fromUnix(readRow.published).local.format("yyyy-MM-dd HH:mm") & "  (" & ago & ")", ageHeat(age))
  let content = cutUtf8(readContent(), MaxReadBytes)
  let words = content.splitWhitespace().len
  push("READ", $max(words div 220, 1) & " min  ·  " & $words & " words", cDim)
  if loading: push("", "loading full text ...", cHot)
  elif wantsPage(body.text) and full.len == 0 and body.url.len > 0:
    push("", "no full text found, feed text below (o opens the page)", cDimmer)
  push("", "", cText)
  for paragraph in content.split('\n'):
    let p = paragraph.strip()
    if p.len == 0 or p.startsWith(ImageMarker): continue   # pictures are not shown
    for line in wrap(p, cols): push("", line, cText)
    push("", "", cText)
