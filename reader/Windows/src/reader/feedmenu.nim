## Right click on a feed name in SOURCES: a small glass popup at the mouse (closes when anything else is clicked).
import std/[strutils, times, uri]
import winim/lean
import winim/shell
import glassui/[glassdialog, imguilite]
import queries
import glassui/palette
from feedcore/fetcher import checkFeed
import ../../../../reader2/Windows/src/reader2/askdlg

const
  Scale = 1.25'f32               # the popups' text is larger than the glass dialogs' usual size; layout grows with it
  Width = int32(230 * Scale)
  Height = int32(180 * Scale) - 12
  StatsWidth = int32(480 * Scale)
  StatsHeight = int32(544 * Scale) - 12   # one more row: the Check result under the buttons

proc px(value: float32): float32 = value * Scale   ## a layout distance at the popups' text size

var findFeed*: proc (address, failedUrl: string)   ## set by commands: looks for feeds on a site like :add (picker / status line);
                                                   ## a failed feed (failedUrl) takes the found address instead of a new feed
var deleteFeed*: proc (url: string)                ## set by commands: deletes the feed after a yes (a dead site)

proc whenText(unix: int64): string =
  if unix <= 0: "-" else: fromUnix(unix).local.format("yyyy-MM-dd HH:mm")

const
  CheckIcon = "\xE2\x9C\x93"   # ✓
  CrossIcon = "\xE2\x9C\x97"   # ✗

proc showNotice*(owner: HWND, title, message: string) =
  ## A small glass window with one message and OK (the outcome of the stats window's "Find feed").
  const NoticeWidth = int32(420 * Scale)
  const NoticeHeight = int32(170 * Scale) - 12
  discard openGlassDialog(owner, title, NoticeWidth, NoticeHeight, 0, false, proc (d: GlassDialog) =
    cursor(px(20), 60); help(message, NoticeWidth.float32 - px(40))
    cursor(NoticeWidth.float32 - 14 - px(84), NoticeHeight.float32 - px(46))
    if button("OK", px(84), px(32)): d.requestClose(), fontScale = Scale)

proc lastFetchText(stats: FeedStats): string =
  ## When the feed was fetched last, how it went and by whom (the feed daemon or this computer).
  if stats.lastFetch <= 0 and stats.error.len == 0: return "-"
  result = if stats.lastFetch > 0: whenText(stats.lastFetch) & "   " else: ""
  result.add(if stats.error.len > 0: CrossIcon & " " & stats.error else: CheckIcon & " OK")
  if stats.fetchedBy == "daemon": result.add "   (feed daemon)"   # who fetched: the daemon's try or the own fetcher's
  elif stats.fetchedBy == "reader": result.add "   (this computer)"

proc showStats*(owner: HWND, feedTitle: string, stats: FeedStats, hourly: seq[int]) =
  ## `hourly`: stories per hour, the last entry is the current hour (the 48 h bars of the main window's top strip).
  let rows = [("Website", if stats.site.len > 0: stats.site else: "-"), ("Feed address", stats.url),
              ("Stories", $stats.total & "  (" & $stats.unread & " unread, " & $stats.read & " read, " & $stats.starred & " starred)"),
              ("Newest story", whenText(stats.newest)),
              ("Oldest story", whenText(stats.oldest)),
              ("Last 7 days", $stats.last7 & " stories"),
              ("Last 30 days", $stats.last30 & " stories  (" & formatFloat(stats.last30 / 30, ffDecimal, 1) & " per day)"),
              ("Last fetch", lastFetchText(stats))]
  var checkResult = "fetches the feed once now"
  var checkPending = false   # set by the click: the next frame shows "checking ..." before the request blocks
  let window = openGlassDialog(owner, "Details: " & feedTitle, StatsWidth, StatsHeight, 120, false, proc (d: GlassDialog) =
    var y = 56.0'f32
    for rowIndex, (label, value) in rows:
      cursor(px(20), y); text(label)
      cursor(px(140), y)
      if rowIndex == rows.high and stats.error.len > 0: textStatus(value, false, StatsWidth.float32 - px(160))   # Last fetch failed: red
      else: help(value, StatsWidth.float32 - px(160))
      if rowIndex < 2 and value.startsWith("http") and itemLink():   # Website / Feed address open in the browser
        discard ShellExecuteW(0, newWideCString("open"), newWideCString(value), nil, nil, SW_SHOWNORMAL)
      y += px(30)
    cursor(px(20), y + px(6)); text("Stories per hour, last " & $hourly.len & " h")
    let chartTop = y + px(38)
    let chartHeight = px(80)
    let barWidth = (StatsWidth.float32 - px(40)) / max(1, hourly.len).float32
    var tallest = 1
    for count in hourly: tallest = max(tallest, count)
    let colors = currentPalette()
    for index, count in hourly:
      let barHeight = if count == 0: 1.0'f32 else: max(2.0'f32, chartHeight * count.float32 / tallest.float32)
      cursor(px(20) + index.float32 * barWidth, chartTop + chartHeight - barHeight)
      if count == 0: rect(max(1.0'f32, barWidth - 1), barHeight, colors.muted, 0.4)
      else: rect(max(1.0'f32, barWidth - 1), barHeight, colors.hot)
    cursor(px(20), chartTop + chartHeight + px(6)); text("peak " & $tallest & " per hour")
    let checkY = chartTop + chartHeight + px(36)
    cursor(px(20), checkY)
    if button("Check", px(84), px(32)) and not checkPending:
      checkPending = true
      checkResult = "checking ..."
      d.runAfterFrame(proc () =   # nothing is stored; the request blocks up to 10 s
        let outcome = checkFeed(stats.url, 10, "Reader/0.1", "")
        checkResult = now().format("HH:mm:ss") & "   " & (if outcome.status == "OK": CheckIcon & " OK" & (if outcome.title.len > 0: " - " & outcome.title else: "")
                                                          else: CrossIcon & " " & outcome.status)
        checkPending = false)
    cursor(px(114), checkY)
    if button("Find feed", px(96), px(32)) and findFeed != nil:   # the website, else the feed's host: the feed address itself is already subscribed
      let feedUri = parseUri(stats.url)
      let address = if stats.site.len > 0: stats.site else: feedUri.scheme & "://" & feedUri.hostname
      let failed = if stats.error.len > 0: stats.url else: ""
      d.requestClose()
      d.runAfterFrame(proc () = findFeed(address, failed))   # after the window is gone: a notice it opens takes the focus
    cursor(px(220), checkY)
    if button("Delete feed", px(104), px(32)) and deleteFeed != nil:
      let url = stats.url
      d.requestClose()
      d.runAfterFrame(proc () = deleteFeed(url))   # its question box takes the focus: only after the window is gone
    cursor(px(20), checkY + px(44)); help(checkResult, StatsWidth.float32 - px(140))   # left of Close
    cursor(StatsWidth.float32 - 14 - px(84), StatsHeight.float32 - px(46))
    if button("Close", px(84), px(32)): d.requestClose(), fontScale = Scale)
  window.closeOnDeactivate = true   # a click anywhere else closes it

proc openFeedMenu*(owner: HWND, screenX, screenY: int32, feedTitle: string, stats: FeedStats, hourly: seq[int], onRename: proc (newTitle: string),
                   pictures: bool, onPictures: proc ()) =
  ## "Rename feed" asks for the new name in a glass dialog and hands it to `onRename`; "Details" shows `stats`;
  ## "Pictures" switches the feed's pictures in READ (`pictures`: on now) through `onPictures`.
  let drawMenu = proc (d: GlassDialog) =
    let buttonWidth = Width.float32 - 28
    cursor(14, 52)
    if button("Rename feed", buttonWidth, px(32)):
      d.runAfterFrame(proc () =   # the popup closes by itself when the dialog takes the focus
        ask(owner, "Rename feed", "New name of \"" & feedTitle & "\"", "",
            proc (value: string): string =
              onRename(value.strip())
              ""))
    cursor(14, 52 + px(40))
    if button("Details", buttonWidth, px(32)):
      d.runAfterFrame(proc () = showStats(owner, feedTitle, stats, hourly))
    cursor(14, 52 + px(80))
    if button(if pictures: "Pictures: on" else: "Pictures: off", buttonWidth, px(32)):
      d.requestClose()
      onPictures()
  let menu = openGlassDialog(owner, feedTitle, Width, Height, 0, false, drawMenu, atX = screenX, atY = screenY, fontScale = Scale)
  menu.closeOnDeactivate = true
