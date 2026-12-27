## One frame and the timers: takes in what the background threads delivered, then draws.
##
## Input:  events of the feed link, fetch progress, loaded texts and pictures, found feeds; the id of a timer that fired.
## Output: the shared state brought up to date and the frame drawn; a started fetch when the last one is long ago; a repaint
##         request after a timer (not for the program icon's).
from std/times import epochTime
import feedlink
import win
import ../state/state, ../model/model, ../readtext/pictures, ../readtext/readtext, ../fetching/fetching, ../draw/draw
import ../commands/commands

proc collectEvents() =
  ## What the background threads delivered since the last frame: daemon events, fetch progress, full texts.
  collectLink()
  if refreshing: collectRefresh()
  elif linkBuiltinActive() and epochTime() - lastRefresh > AutoRefreshSec: startRefreshNow(manual = false)
  collectTexts()
  collectPictures()
  collectSeek()
  collectSearchCounts()
  syncRead()

proc appRender*() =
  collectEvents()
  render()

proc appTimer*(timerId: int) =
  if timerId == IconTimer:
    if refreshing or epochTime() < iconTurnUntil: nextIconFrame()
    else:
      killTimer(IconTimer)
      resetIcon()
    return                       # the window itself needs no repaint
  if timerId == FileTimer:
    killTimer(FileTimer)
    reloadPrefsFile()
    reloadFeedsFile()
  if timerId == DaemonTimer: daemonTick()
  if timerId == MessageTimer: killTimer(MessageTimer)   # the repaint below lets the message go
  if timerId == SearchTimer:
    killTimer(SearchTimer)
    if mode == mSearch: rebuildView(0)
  if timerId == ClockTimer:
    let minute = nowUnix() div 60
    if minute != lastMinute:
      lastMinute = minute
      recomputeHeat()
  invalidate()
