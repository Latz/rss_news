## The window itself: what layout.txt keeps, maximize, close to tray.
import std/[sets, strutils, os, algorithm]
import winim/lean
import glassui/[glassdialog, imguilite]
import tray, uistate

proc layoutFile*(r: Reader): string = r.stateFile.parentDir / "layout.txt"

proc layoutState*(r: Reader): string =
  ## What layout.txt keeps besides the sizes: the selected feed or folder and the closed folders.
  if r.feedId != 0: result = "feed:" & $r.feedId
  elif r.folderId != 0: result = "folder:" & $r.folderId
  var closed: seq[int64]
  for id in r.collapsed: closed.add id
  closed.sort()
  for id in closed: result.add " " & $id

proc loadLayout*(r: Reader) =
  ## "sourcesW storiesW windowW windowH [feed:<id> | folder:<id>] folderId..." (the selection, the closed folders);
  ## missing or broken values: the defaults.
  r.sourcesW = SourcesW; r.storiesW = StoriesW; r.winW = Width; r.winH = Height
  var parts: seq[string]
  try: parts = strutils.splitWhitespace(readFile(r.layoutFile))
  except CatchableError: return
  try:
    if parts.len >= 2:   # older files have only the two column widths
      r.sourcesW = max(parseFloat(parts[0]).float32, MinColumn); r.storiesW = max(parseFloat(parts[1]).float32, MinColumn)
    if parts.len >= 4:
      r.winW = max(int32(parseInt(parts[2])), MinWidth); r.winH = max(int32(parseInt(parts[3])), MinHeight)
  except ValueError: discard
  for token in parts[min(4, parts.len) .. ^1]:
    try:
      if token.startsWith("feed:"): r.feedId = parseBiggestInt(token[5 .. ^1])
      elif token.startsWith("folder:"): r.folderId = parseBiggestInt(token[7 .. ^1])
      else: r.collapsed.incl parseBiggestInt(token)
    except ValueError: discard

proc saveLayout*(r: Reader) =
  var (w, h) = r.dialog.size
  if r.maximized:   # the size to come back to, not the monitor's
    w = r.restoreRect.right - r.restoreRect.left; h = r.restoreRect.bottom - r.restoreRect.top
  r.savedLayout = r.layoutState()
  try: writeFile(r.layoutFile, $int(r.sourcesW) & " " & $int(r.storiesW) & " " & $w & " " & $h & " " & r.savedLayout)
  except CatchableError: discard   # a convenience; a read-only folder must not block closing

proc toggleMaximize*(r: Reader) =
  ## Fills the work area of the window's monitor (taskbar stays visible), or goes back to the size and place before.
  ## Called after a frame: resizing re-creates the back buffer.
  let hwnd = r.dialog.hwnd
  var area: RECT
  if r.maximized:
    area = r.restoreRect
  else:
    discard GetWindowRect(hwnd, addr r.restoreRect)
    var info = MONITORINFO(cbSize: DWORD(sizeof(MONITORINFO)))
    discard GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), addr info)
    area = info.rcWork
  r.maximized = not r.maximized
  discard SetWindowPos(hwnd, 0, area.left, area.top, area.right - area.left, area.bottom - area.top,
                       SWP_NOZORDER or SWP_NOACTIVATE)

proc toTray*(r: Reader) =
  var unread = 0
  for f in r.feeds: unread += f.unread
  hideToTray(r.dialog.hwnd, "reader2 - " & $unread & " unread",
             proc () = discard PostMessageW(r.dialog.hwnd, WM_CLOSE, 0, 0))   # "Quit" in the tray menu

proc drawTitleButtons*(r: Reader) =
  ## Left of the close button: maximize / restore, and "close to tray" (segmdl2 ChromeMaximize / ChromeRestore,
  ## ChromeMinimize). The window changes after the frame.
  if titleButton((if r.maximized: RestoreGlyph else: MaximizeGlyph) & "##maximize", 1):
    r.dialog.runAfterFrame(proc () = r.toggleMaximize())
  if titleButton(TrayGlyph & "##tray", 2):
    r.dialog.runAfterFrame(proc () = r.toTray())
