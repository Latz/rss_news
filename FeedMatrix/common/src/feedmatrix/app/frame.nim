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
  ## Input:  none (the queues of the background threads)
  ## Output: the shared state brought up to date; a refresh started when it is due
  collectLink()
  if refreshing: collectRefresh()
  elif linkBuiltinActive() and epochTime() - lastRefresh > AutoRefreshSec: startRefreshNow(manual = false)
  showStartAlerts()
  collectTexts()
  collectPictures()
  collectSeek()
  collectSearchCounts()
  syncRead()

proc appRender*() =
  ## One frame: takes over what the background threads delivered, then draws the window.
  ## Input:  none (the shared state)
  ## Output: the window's content
  collectEvents()
  growNearEnd()
  render()

proc turnIcon() =
  ## One icon frame while something is fetched, else the timer ends and the icon is still again.
  ## Input:  none (refreshing, iconTurnUntil)
  ## Output: the next icon frame, or IconTimer stopped
  if refreshing or epochTime() < iconTurnUntil: nextIconFrame()
  else:
    killTimer(IconTimer)
    resetIcon()

proc appTimer*(timerId: int) =
  ## A window timer fired: does its work (icon frame, changed files, daemon, message, search, clock).
  ## Input:  timerId: one of the ...Timer constants
  ## Output: changes of the shared state, one-shot timers stopped, a repaint request (none for the icon)
  if timerId == IconTimer:
    turnIcon()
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
  if clientSize()[0] <= 0: collectEvents()   # minimized: there are no frames, new stories (alerts) are taken over here
  else: invalidate()
