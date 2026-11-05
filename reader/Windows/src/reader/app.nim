## reader's main window: SignalGrid's dense terminal look and keys (Direct2D, j/k with counts, gg/G, `:` commands,
## mode chip, `?` help) on the reader store (folders, OPML, FTS5 search) with reader2's full text in the READ pane.
## SOURCES | STORIES | READ, a top strip and a status line. State is module-level, like SignalGrid's app.nim.
## This module holds the entry points for the window procedure; the parts, in dependency order:
##   state (shared state, helpers) -> model (lists, selection) -> readtext (READ content) -> fetching (fetcher, daemon,
##   settings) -> commands (`:` line) -> input (keys) -> draw (one frame) -> app
import std/[math, times]
import feedlink
import store
from std/os import `/`, fileExists
import ../../../../reader2/Windows/src/reader2/settings
import ../../../../SignalGrid/Windows/src/gfx
import win
import state, model, readtext, fetching, commands, input, draw

# ---------------------------------------------------------------- entry points for the window procedure
proc appFilesChanged*() =
  ## One of the watched files changed (WM_FILECHANGED); an editor writes in several steps, so wait a moment.
  setTimer(FileTimer, FileSettleMs)

proc appInit*(database: PDb, dir, feedState: string) =
  db = database
  workDir = dir
  stateFile = feedState
  prefsPath = dir / "settings.json"
  feedsPath = dir / "feeds.json"
  loadPrefs()
  if fileExists(feedsPath): reloadFeedsFile(startup = true)
  else: writeFeedsFile()
  reloadCounts()
  recomputeHeat()
  rebuildView(0)

proc appFont*(dpi: float32): (string, float32) =
  dpiScale = dpi
  (fontName, float32(fontPt) * dpiScale)

proc appSetDpi*(scale: float32) =
  dpiScale = scale
  applyFont()

proc appShown*() =
  ## The window is visible: clock timer and the feed link. Its first event starts the own fetching when no daemon runs.
  setTimer(ClockTimer, 30_000)
  watchFiles(workDir, @["settings.json", "feeds.json"])
  startLink(linkConfig())

proc collectEvents() =
  ## What the background threads delivered since the last frame: daemon events, fetch progress, full texts.
  collectLink()
  if refreshing: collectRefresh()
  elif linkBuiltinActive() and epochTime() - lastRefresh > AutoRefreshSec: startRefreshNow(manual = false)
  collectTexts()
  collectSeek()
  syncRead()

proc appRender*() =
  collectEvents()
  render()

proc appKey*(key: Key, letter: char): bool = onKeyDown(key, letter)

proc appChar*(ch: int) =
  ## A typed character (Esc = 27, Enter = 13, Backspace = 8 included).
  if showHelp:
    if ch in [27, ord('q'), ord('?')]:
      showHelp = false
      invalidate()
    return
  if picker.len > 0:   # Enter, Esc and the arrows come through onKeyDown
    case chr(ch)
    of 'j': pickerMove(1)
    of 'k': pickerMove(-1)
    of 'q': pickerClose()
    else: discard
    invalidate()
    return
  if mode != mNormal: inputChar(ch)
  elif deleting.kind != nkAll:
    if ch >= 32:
      confirmDelete(ch in [ord('y'), ord('Y')])
      invalidate()
  elif ch > 32 and not ctrlDown(): normalChar(ch)   # Space comes as kSpace

proc appTimer*(id: int) =
  if id == FileTimer:
    killTimer(FileTimer)
    reloadPrefsFile()
    reloadFeedsFile()
  if id == ClockTimer:
    let minute = nowUnix() div 60
    if minute != lastMinute:
      lastMinute = minute
      recomputeHeat()
  invalidate()


proc scrollList(top: int) =
  ## The list moves, the selection stays; headlines leaving over the top edge count as read.
  let old = topPos
  topPos = clamp(top, 0, view.len)   # view.len: the last headline has left over the top edge too
  for i in old ..< topPos: markRead(i, true)
  listFree = true

proc onListBar(mx, my: float32): bool =
  ## The right 10 px of STORIES (mirrors draw.scrollbar, which is always shown there).
  view.len > 0 and my >= lyListY and mx < lyCenX + lyCenW and mx >= lyCenX + lyCenW - 10

proc dragListBar(my: float32) =
  ## The thumb's centre follows the mouse (inverse of draw.scrollbar, total = view.len + rows).
  let thumb = max(8'f32, lyListH * lyListRows.float32 / float32(view.len + lyListRows))
  let f = clamp((my - lyListY - thumb / 2) / max(1'f32, lyListH - thumb), 0, 1)
  scrollList(int(round(f * float32(view.len))))

proc appWheel*(up: int, ctrl: bool, mx: float32) =
  if ctrl: fontStep(if up > 0: 1 else: -1)
  elif lyReadRows > 0 and mx >= lyReadX:
    readTop = clamp(readTop - up * 3, 0, readMax())
  elif mx < lyNavW:   # the list moves, the selection stays
    navTop = clamp(navTop - up * 3, 0, max(0, nav.len - max(1, lyNavRows)))
    navFree = true
  else: scrollList(topPos - up * 3)
  invalidate()

proc borderAt(mx: float32): int =
  ## 1: the border between the feed list and the stories, 2: between the stories and READ (4 px either side), else 0.
  if lyNavW > 0 and abs(mx - lyNavW) <= 4: 1
  elif lyReadRows > 0 and abs(mx - lyReadX) <= 4: 2
  else: 0

proc appOverBorder*(mx: float32): bool = dragging in 1 .. 2 or (dragging == 0 and borderAt(mx) != 0)

proc appMouseUp*() =
  if dragging != 0:
    if dragging != 3: savePrefs()
    dragging = 0

proc appMouseMove*(mx, my: float32) =
  if dragging == 3:
    dragListBar(my)
    invalidate()
    return
  if dragging == 1:
    navCols = clamp(int(round(mx / cw)), NavCols.a, NavCols.b)
    invalidate()
    return
  if dragging == 2:
    readPct = clamp(int(round((lyW - mx) / max(1'f32, lyW - lyNavW) * 100)), ReadPcts.a, ReadPcts.b)
    invalidate()
    return
  let row = if mx >= lyCenX and mx < lyCenX + lyCenW and my >= lyListY and topPos + rowAt(my - lyListY) < view.len: rowAt(my - lyListY) else: -1
  if row != hoverRow:
    hoverRow = row
    invalidate()

proc appMouseLeave*() =
  if hoverRow != -1:
    hoverRow = -1
    invalidate()

proc appClick*(mx, my: float32, double: bool) =
  if my < lyY0 + rh: return
  dragging = borderAt(mx)
  if dragging != 0: return
  if mx >= lyNavW and onListBar(mx, my):   # 3: dragging the STORIES scrollbar; the press itself jumps there
    dragging = 3
    dragListBar(my)
    invalidate()
    return
  if mx < lyNavW:
    setFocus(pSources)
    let i = navTop + int((my - lyY0 - rh) / rh)
    if i >= 0 and i < nav.len and i != navSel:
      navSel = i
      query = ""
      rebuildView(0)
      topPos = 0
  elif mx < lyCenX + lyCenW:
    focus = pStories
    if my < lyListY: sortBy(headerCol(mx - lyCenX))
    else:
      let p = topPos + rowAt(my - lyListY)
      if p >= 0 and p < view.len:
        selectStory(p, mouse = true)
        if double: openSel()
  elif lyReadRows > 0:
    setFocus(pRead)
    let top = lyY0 + rh * 1.5        # where drawRead puts the first text line, at lyReadX + 1 + cw
    let n = if my >= top and mx >= lyReadX + 1 + cw:
              linkAt(readTop + int((my - top) / rh), int((mx - lyReadX - 1 - cw) / cw))
            else: 0
    if n > 0:
      if not double: openLink(n)     # the second click of a double click would open it twice
    elif double: openSel()
  invalidate()

proc appShutdown*() =
  killTimer(ClockTimer)
  if navSel < nav.len:
    lastSource = sourceKey(nav[navSel])
    savePrefs()
  stopLink()   # the thread only; the daemon keeps running for the other programs
  creditDwell()
