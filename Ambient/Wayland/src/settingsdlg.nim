## The settings window (Qt twin of ../../Linux/src/settingsdlg.nim): intervals, feeddaemon, theme and the feed list
## (one "Name | URL" per line, as in feeds.txt). Built with the shared widget kit (common/Linux/qtwayland).
import qtwidgets
import settings

type SaveHandler* = proc (s: Settings, feedsText: string, daemonNever: bool) {.nimcall.}

var dialog: Widget   # the open window, nil when none

proc openSettings*(parent: Widget, cur: Settings, feedsText: string, daemonNever: bool, onSave: SaveHandler) =
  if dialog != nil:
    present(dialog)
    return
  let window = newWindow("GlanceNews – Settings", 520, 480, parent, false)
  dialog = window
  var form = newForm()
  let rotate = newSpin(MinRotateSec, MaxRotateSec, cur.rotateSec)
  let refresh = newSpin(MinRefreshMin, MaxRefreshMin, cur.refreshMin)
  let theme = newDropDown(["System", "Dark", "Light"], ord(cur.theme))
  let daemon = newCheck("Use the feeddaemon when it runs", not daemonNever)
  form.addRow("Headline changes every (seconds)", rotate)
  form.addRow("Fetch feeds every (minutes)", refresh)
  form.addRow("Theme", theme)
  form.addWide(daemon)
  let daemonUrl = newEntry(cur.daemonUrl)
  let daemonToken = newEntry(cur.daemonToken, password = true)
  let insecure = newCheck("Accept a self-signed certificate (https)", cur.daemonInsecure)
  form.addRow("External feeddaemon (empty = this computer)", daemonUrl)
  form.addRow("Token", daemonToken)
  form.addWide(insecure)
  let feeds = newMultiLine(feedsText, 180)
  let content = vbox(12)
  margins(content, 16)
  append(content, form.grid)
  append(content, newLabel("Feeds (one per line: Name | URL)"))
  append(content, feeds)
  let cancel: proc () = proc () = close(window)
  let save: proc () = proc () =
    let chosen = Settings(rotateSec: spinValue(rotate), refreshMin: spinValue(refresh),
                          theme: ThemeMode(clamp(selectedOf(theme), 0, ord(ThemeMode.high))),
                          daemonUrl: textOf(daemonUrl), daemonToken: textOf(daemonToken),
                          daemonInsecure: isActive(insecure))
    if onSave != nil: onSave(chosen.clamped, textOf(feeds), not isActive(daemon))
    close(window)
  append(content, footerBox([("Cancel", cancel), ("Save", save)]))
  setChild(window, content)
  onDestroyed(window, proc () = dialog = nil)
  present(window)
