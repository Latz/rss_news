## The feed's Details window (right-click menu, :stats) and the notice of its "Find feed"; the menu itself is drawn by draw.drawPicker.
##
## Input:  the owner window with a title and text (showNotice), or with a feed's title, statistics and stories per hour
##         (showStats).
## Output: the window on the screen; its buttons call findFeed and deleteFeed, which commands sets.
import std/[strutils, times, uri]
import winim/lean
import glassui/[glassdialog, imguilite]
import queries/queries
from win import openUrl
import glassui/palette
import dialogstyle
from feedcore/fetcher import checkFeed
import gettext_i18n

useDomain "feedmatrix"

var scale = 1'f32   # set when a popup opens: its text is as large as the main window's, the layout grows with it

proc px(value: float32): float32 =
  ## A layout distance at the popups' text size.
  ## Input:  value: the distance at scale 1
  ## Output: pixels
  value * scale
proc statsWidth(): float32 =
  ## The width of the stats window.
  ## Input:  none (scale)
  ## Output: pixels
  px(600)
proc statsHeight(): float32 =
  ## The height of the stats window.
  ## Input:  none (scale)
  ## Output: pixels
  px(544) - 12

proc setScale() =
  ## Sets the scale for a window that is about to open.
  ## Input:  none (font settings, the screen's height)
  ## Output: scale
  scale = min(dialogFontScale(), GetSystemMetrics(SM_CYSCREEN).float32 * 0.9 / 544)   # a huge font: Details still fits the screen

var findFeed*: proc (address, failedUrl: string)   ## set by commands: looks for feeds on a site like :add (picker / status line);
                                                   ## a failed feed (failedUrl) takes the found address instead of a new feed
var deleteFeed*: proc (url: string)                ## set by commands: deletes the feed after a yes (a dead site)

proc whenText(unix: int64): string =
  ## A time as text.
  ## Input:  unix: seconds since 1970
  ## Output: "2026-12-27 14:05" in local time, "-" for none
  if unix <= 0: "-" else: fromUnix(unix).local.format("yyyy-MM-dd HH:mm")

const
  CheckIcon = "\xE2\x9C\x93"   # ✓
  CrossIcon = "\xE2\x9C\x97"   # ✗

proc showNotice*(owner: HWND, title, message: string) =
  ## A small glass window with one message and OK (the outcome of the stats window's "Find feed").
  ## Input:  owner: the window it lies over; title: its title; message: its text
  ## Output: the window
  setScale()
  let (noticeWidth, noticeHeight) = (px(420), px(170) - 12)
  discard openGlassDialog(owner, title, int32(noticeWidth), int32(noticeHeight), 0, false, proc (d: GlassDialog) =
    cursor(px(20), 60); textMutedWrapped(message, noticeWidth - px(40))
    cursor(noticeWidth - 14 - px(84), noticeHeight - px(46))
    if button("OK", px(84), px(32)): d.requestClose(), fontScale = scale)

proc lastFetchText(stats: FeedStats): string =
  ## When the feed was fetched last, how it went and by whom (the feed daemon or this computer).
  ## Input:  stats: the feed's numbers
  ## Output: the text, "-" = never fetched
  if stats.lastFetch <= 0 and stats.error.len == 0: return "-"
  result = if stats.lastFetch > 0: whenText(stats.lastFetch) & "   " else: ""
  result.add(if stats.error.len > 0: CrossIcon & " " & stats.error else: CheckIcon & " OK")
  if stats.fetchedBy == "daemon": result.add "   " & tr("(feed daemon)")   # who fetched: the daemon's try or the own fetcher's
  elif stats.fetchedBy == "feedmatrix": result.add "   " & tr("(this computer)")

proc drawRows(rows: openArray[(string, string)], fetchFailed: bool): float32 =
  ## The label/value rows; returns the y below the last one.
  ## Input:  rows: label and value of each; fetchFailed: the last row is shown in red
  ## Output: the y in pixels; an address that was clicked opened in the browser
  result = 56.0'f32
  for rowIndex, (label, value) in rows:
    cursor(px(20), result); text(label)
    cursor(px(152), result)
    if rowIndex == rows.high and fetchFailed: textStatus(value, false, statsWidth() - px(172))   # Last fetch failed: red
    else: textMutedWrapped(value, statsWidth() - px(172))
    if rowIndex < 2 and value.startsWith("http") and itemLink():   # Website / Feed address open in the browser
      openUrl(value)
    result += px(30)

proc drawHourBars(hourly: seq[int], chartTop, chartHeight: float32) =
  ## One bar per hour and the peak below them.
  ## Input:  hourly: stories per hour; chartTop, chartHeight: the chart's place
  ## Output: the chart drawn
  let barWidth = (statsWidth() - px(40)) / max(1, hourly.len).float32
  var tallest = 1
  for count in hourly: tallest = max(tallest, count)
  let colors = currentPalette()
  for index, count in hourly:
    let barHeight = if count == 0: 1.0'f32 else: max(2.0'f32, chartHeight * count.float32 / tallest.float32)
    cursor(px(20) + index.float32 * barWidth, chartTop + chartHeight - barHeight)
    if count == 0: rect(max(1.0'f32, barWidth - 1), barHeight, colors.muted, 0.4)
    else: rect(max(1.0'f32, barWidth - 1), barHeight, colors.hot)
  cursor(px(20), chartTop + chartHeight + px(6)); text(tr("peak $1 per hour", [$tallest]))

proc checkText(url: string): string =
  ## Fetches the feed once and says how it went; nothing is stored; the request blocks up to 10 s.
  ## Input:  url: the feed's address
  ## Output: the outcome with the time, for the window
  let outcome = checkFeed(url, 10, "FeedMatrix/0.1", "")
  result = now().format("HH:mm:ss") & "   "
  if outcome.status != "OK": return result & CrossIcon & " " & outcome.status
  result.add CheckIcon & " OK"
  if outcome.title.len > 0: result.add " - " & outcome.title

proc findFeedOf(stats: FeedStats) =
  ## Looks on the website, else on the feed's host: the feed address itself is already subscribed.
  ## Input:  stats: the feed's numbers
  ## Output: `findFeed` called with the address; the feed is to be replaced only when it failed
  let feedUri = parseUri(stats.url)
  let address = if stats.site.len > 0: stats.site else: feedUri.scheme & "://" & feedUri.hostname
  findFeed(address, if stats.error.len > 0: stats.url else: "")

proc showStats*(owner: HWND, feedTitle: string, stats: FeedStats, hourly: seq[int]) =
  ## `hourly`: stories per hour, the last entry is the current hour (the 48 h bars of the main window's top strip).
  ## Input:  owner: the window it lies over; feedTitle: the feed's title; stats: its numbers; hourly: as above
  ## Output: the window; its buttons check the feed, look for another address or delete it
  let rows = [(tr("Website"), if stats.site.len > 0: stats.site else: "-"), (tr("Feed address"), stats.url),
              (tr("Stories"), tr("$1  ($2 unread, $3 read, $4 starred)", [$stats.total, $stats.unread, $stats.read, $stats.starred])),
              (tr("Newest story"), whenText(stats.newest)),
              (tr("Oldest story"), whenText(stats.oldest)),
              (tr("Last 7 days"), trn("$1 story", "$1 stories", stats.last7, stats.last7)),
              (tr("Last 30 days"), trn("$1 story  ($2 per day)", "$1 stories  ($2 per day)", stats.last30, stats.last30, formatFloat(stats.last30 / 30, ffDecimal, 1))),
              (tr("Last fetch"), lastFetchText(stats))]
  setScale()
  var checkResult = tr("fetches the feed once now")
  var checkPending = false   # set by the click: the next frame shows "checking ..." before the request blocks
  let window = openGlassDialog(owner, tr("Details: $1", [feedTitle]), int32(statsWidth()), int32(statsHeight()), 120, false, proc (d: GlassDialog) =
    let y = drawRows(rows, stats.error.len > 0)
    cursor(px(20), y + px(6)); text(tr("Stories per hour, last $1 h", [$hourly.len]))
    let chartTop = y + px(38)
    let chartHeight = px(80)
    drawHourBars(hourly, chartTop, chartHeight)
    let checkY = chartTop + chartHeight + px(36)
    cursor(px(20), checkY)
    if button(tr("Check"), px(84), px(32)) and not checkPending:
      checkPending = true
      checkResult = tr("checking ...")
      d.runAfterFrame(proc () =
        checkResult = checkText(stats.url)
        checkPending = false)
    cursor(px(114), checkY)
    if button(tr("Find feed"), px(116), px(32)) and findFeed != nil:
      d.requestClose()
      d.runAfterFrame(proc () = findFeedOf(stats))   # after the window is gone: a notice it opens takes the focus
    cursor(px(240), checkY)
    if button(tr("Delete feed"), px(124), px(32)) and deleteFeed != nil:
      let url = stats.url
      d.requestClose()
      d.runAfterFrame(proc () = deleteFeed(url))   # its question box takes the focus: only after the window is gone
    cursor(px(20), checkY + px(44)); textMutedWrapped(checkResult, statsWidth() - px(140))   # left of Close
    cursor(statsWidth() - 14 - px(100), statsHeight() - px(46))
    if button(tr("Close"), px(100), px(32)): d.requestClose(), fontScale = scale)
  window.closeOnDeactivate = true   # a click anywhere else closes it
