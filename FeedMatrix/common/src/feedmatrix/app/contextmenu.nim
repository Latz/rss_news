## The menu of a feed in SOURCES (right click or menu key): rename, details, pictures on / off, alert on / off, delete.
##
## Input:  a mouse position in window coordinates (appRightClick); the selected row (appMenuPoint).
## Output: the feed selected and its menu open in the shared state, whose entries rename the feed, show its statistics switch
##         its pictures or alert or delete it after a question; appMenuPoint: where the menu key opens the menu, ok = false if no feed is selected in view.
import std/[tables, times]
from std/strutils import strip
from feedseeker import FoundFeed
import queries/queries
from reader2/askdlg import ask
import gfx
import win, feedmenu
import ../state/state, ../model/model, ../readtext/pictures, ../undo/undo
import ../commands/commands
import gettext_i18n

useDomain "feedmatrix"

proc appMenuPoint*(): tuple[x, y: float32, ok: bool] =
  ## The menu key / Shift-F10: a point on the selected SOURCES row (window coordinates) when it is a feed in view.
  ## Input:  none (focus, selection and layout of the shared state)
  ## Output: x, y: where the menu opens; ok = false: no feed is selected in view
  let visibleRow = selectedNavIndex - firstVisibleNavIndex
  if focus == pSources and layoutNavWidth > 0 and selectedNavIndex in 0 ..< nav.len and nav[selectedNavIndex].kind == nkFeed and
     visibleRow in 0 ..< layoutNavRows:
    result = (cw * 3, layoutTopY + rh * (float32(visibleRow) + 1.5), true)

proc appRightClick*(mouseX, mouseY: float32) =
  ## A feed name in SOURCES: select it and open its menu beside the mouse.
  ## Input:  mouse position
  ## Output: the feed selected and `picker` / `pickerMenu` filled with its menu, a repaint request; nothing beside a feed's row
  if showHelp or picker.len > 0 or undoOpen: return
  if mouseX >= layoutNavWidth: return
  let navIndex = firstVisibleNavIndex + int((mouseY - layoutTopY - rh) / rh)
  if mouseY < layoutTopY + rh or navIndex < 0 or navIndex >= nav.len or nav[navIndex].kind != nkFeed: return
  if navIndex != selectedNavIndex:
    selectedNavIndex = navIndex
    query = ""
    rebuildView(0)
    firstVisibleStoryIndex = 0
    invalidate()
  let (feedId, title, url) = (nav[navIndex].id, nav[navIndex].label, nav[navIndex].url)
  let pictures = feedPictures(feedId)   # its own setting, also while :images all is on
  let alert = feedAlert(feedId)
  picker = @[FoundFeed(title: tr("Rename feed")), FoundFeed(title: tr("Details")),
             FoundFeed(title: if pictures: tr("Pictures: on") else: tr("Pictures: off")),
             FoundFeed(title: if alert: tr("Alert: on") else: tr("Alert: off")),
             FoundFeed(title: tr("Delete feed"))]
  pickerMenu = @[
    proc () = ask(hwnd, tr("Rename feed"), tr("New name of \"$1\"", [title]), "", proc (value: string): string =
      renameFeed(feedId, value.strip())
      ""),
    proc () = showStats(hwnd, title, database.feedStats(feedId, epochTime().int64), @(heatMap.counts.getOrDefault(feedId))),
    proc () = setPictures(feedId, not pictures),
    proc () = setAlert(feedId, not alert),
    proc () =
      if not offerTwins(title, feedId):
        deleteFeedUrl(url)
        (pickerMenuX, pickerMenuY) = (mouseX, mouseY)]
  pickerSel = 0
  pickerSite = title
  (pickerMenuX, pickerMenuY) = (mouseX, mouseY)
  invalidate()
