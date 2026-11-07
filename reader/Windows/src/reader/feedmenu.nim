## Right click on a feed name in SOURCES: a small glass popup at the mouse (closes when anything else is clicked).
import std/[strutils, times]
import winim/lean
import glassui/[glassdialog, imguilite]
import queries
import glassui/palette
import ../../../../reader2/Windows/src/reader2/askdlg

const
  Width = 230'i32
  Height = 180'i32
  StatsWidth = 480'i32
  StatsHeight = 450'i32

proc whenText(unix: int64): string =
  if unix <= 0: "-" else: fromUnix(unix).local.format("yyyy-MM-dd HH:mm")

proc showStats*(owner: HWND, feedTitle: string, stats: FeedStats, hourly: seq[int]) =
  ## `hourly`: stories per hour, the last entry is the current hour (the 48 h bars of the main window's top strip).
  let rows = [("Address", stats.url),
              ("Stories", $stats.total & "  (" & $stats.unread & " unread, " & $stats.read & " read, " & $stats.starred & " starred)"),
              ("Newest story", whenText(stats.newest)),
              ("Oldest story", whenText(stats.oldest)),
              ("Last 7 days", $stats.last7 & " stories"),
              ("Last 30 days", $stats.last30 & " stories  (" & formatFloat(stats.last30 / 30, ffDecimal, 1) & " per day)"),
              ("Last fetch", whenText(stats.lastFetch)),
              ("Last error", if stats.error.len > 0: stats.error else: "none")]
  let window = openGlassDialog(owner, "Stats: " & feedTitle, StatsWidth, StatsHeight, 120, false, proc (d: GlassDialog) =
    var y = 56.0'f32
    for (label, value) in rows:
      cursor(20, y); text(label)
      cursor(140, y); help(value, StatsWidth.float32 - 160)
      y += 30
    cursor(20, y + 6); text("Stories per hour, last " & $hourly.len & " h")
    let chartTop = y + 38
    let chartHeight = 80.0'f32
    let barWidth = (StatsWidth.float32 - 40) / max(1, hourly.len).float32
    var tallest = 1
    for count in hourly: tallest = max(tallest, count)
    let colors = currentPalette()
    for index, count in hourly:
      let barHeight = if count == 0: 1.0'f32 else: max(2.0'f32, chartHeight * count.float32 / tallest.float32)
      cursor(20 + index.float32 * barWidth, chartTop + chartHeight - barHeight)
      if count == 0: rect(max(1.0'f32, barWidth - 1), barHeight, colors.muted, 0.4)
      else: rect(max(1.0'f32, barWidth - 1), barHeight, colors.hot)
    cursor(20, chartTop + chartHeight + 6); text("peak " & $tallest & " per hour")
    cursor(StatsWidth.float32 - 14 - 84, StatsHeight.float32 - 46)
    if button("Close", 84, 32): d.requestClose())
  window.closeOnDeactivate = true   # a click anywhere else closes it

proc openFeedMenu*(owner: HWND, screenX, screenY: int32, feedTitle: string, stats: FeedStats, hourly: seq[int], onRename: proc (newTitle: string),
                   pictures: bool, onPictures: proc ()) =
  ## "Rename feed" asks for the new name in a glass dialog and hands it to `onRename`; "Stats" shows `stats`;
  ## "Pictures" switches the feed's pictures in READ (`pictures`: on now) through `onPictures`.
  let drawMenu = proc (d: GlassDialog) =
    let buttonWidth = Width.float32 - 28
    cursor(14, 52)
    if button("Rename feed", buttonWidth, 32):
      d.runAfterFrame(proc () =   # the popup closes by itself when the dialog takes the focus
        ask(owner, "Rename feed", "New name of \"" & feedTitle & "\"", "",
            proc (value: string): string =
              onRename(value.strip())
              ""))
    cursor(14, 92)
    if button("Stats", buttonWidth, 32):
      d.runAfterFrame(proc () = showStats(owner, feedTitle, stats, hourly))
    cursor(14, 132)
    if button(if pictures: "Pictures: on" else: "Pictures: off", buttonWidth, 32):
      d.requestClose()
      onPictures()
  let menu = openGlassDialog(owner, feedTitle, Width, Height, 0, false, drawMenu, atX = screenX, atY = screenY)
  menu.closeOnDeactivate = true
