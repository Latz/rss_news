## PaperDesk's feed list dialog on Wayland: the stand-in for ../../src/feedsettings.nim (the shared ImGui feed editor of
## the Windows programs). One feed per line, "Name | Address"; a line starting with "#" is a feed switched off. With OK
## new addresses are checked once (is there a feed?), then the list goes to the database, feeds.txt and the daemon.
import std/[sets, strutils]
import feedcore/[feedrules, fetcher]
import qtwidgets
import appinfo, host

var dialog: Widget            # the open window, nil when none

proc feedsText(rows: seq[FeedRow]): string =
  for row in rows:
    result.add (if row.enabled: "" else: "# ") & (if row.name.len > 0: row.name & " | " else: "") & row.url & "\n"

proc parseRows(text: string, old: seq[FeedRow]): seq[FeedRow] =
  ## The lines back into rows; what a row carries besides name / address / on (category, weights) stays.
  var seen: HashSet[string]
  for raw in text.splitLines:
    var line = raw.strip
    if line.len == 0: continue
    var enabled = true
    if line.startsWith("#"):
      enabled = false
      line = line[1 .. ^1].strip
    var name = ""
    var url = line
    let bar = line.find('|')
    if bar >= 0:
      name = line[0 ..< bar].strip
      url = line[bar + 1 .. ^1].strip
    if not (url.startsWith("http://") or url.startsWith("https://")) or url in seen: continue
    seen.incl url
    var row = FeedRow(url: url, name: name, enabled: enabled)
    for previous in old:
      if previous.url == url:
        row = previous
        row.name = (if name.len > 0: name else: previous.name)
        row.enabled = enabled
    result.add row

proc germanTexts(): FeedTexts =
  result = defaultFeedTexts()
  if not german: return
  result.noValidFeed = "Unter dieser Adresse gibt es keinen gültigen RSS/Atom-Feed."
  result.noConnection = "Keine Verbindung – Adresse oder Netzwerk prüfen."
  result.notFound = "Nicht gefunden (404)."
  result.serverAnswers = "Der Server antwortet mit {0}."
  result.couldNotCheck = "Der Feed konnte nicht geprüft werden."
  result.errorPrefix = "Fehler: "

proc showFeedSettings*(owner: pointer, onSaved: proc ()) =
  ## Non-blocking, modal for the main window. OK applies the list (new addresses must be feeds), Cancel changes nothing.
  if dialog != nil:
    present(dialog)
    return
  let old = feedRows()
  let window = newWindow(if german: "PaperDesk – Feeds" else: "Feeds", 760, 560, owner, true)
  dialog = window
  let content = vbox(10)
  margins(content, 16)
  append(content, newLabel(if german: "Ein Feed pro Zeile: Name | Adresse. Ein # am Zeilenanfang schaltet ihn aus."
                           else: "One feed per line: Name | Address. A # at the start switches it off.", wrap = true))
  let editor = newMultiLine(feedsText(old), 360)
  expand(editor, true, true)
  append(content, editor)
  let status = newLabel("", wrap = true)
  append(content, status)
  let cancel: proc () = proc () = close(window)
  let ok: proc () = proc () =
    let rows = parseRows(textOf(editor), old)
    if rows.len == 0:
      setText(status, if german: "Mindestens ein gültiger Feed wird gebraucht." else: "At least one valid feed is needed.")
      return
    var known: HashSet[string]
    for row in old: known.incl row.url
    for row in rows:
      if row.url in known: continue
      setText(status, (if german: "Wird geprüft: " else: "Checking: ") & row.url)
      let outcome = checkFeed(row.url, 10, appInfo().userAgent, "")
      let problem = feedCheckMessage(outcome.status, germanTexts())
      if problem.len > 0:
        setText(status, row.url & ": " & problem)
        return
    if rows != old and applyFeedRows(rows) and onSaved != nil: onSaved()
    close(window)
  append(content, footerBox([((if german: "Abbrechen" else: "Cancel"), cancel), ("OK", ok)]))
  setChild(window, content)
  onDestroyed(window, proc () = dialog = nil)
  present(window)

proc feedDialogOpen*(): bool = dialog != nil

proc feedDialogWidget*(): Widget = dialog   ## the open dialog (self test: screenshot), nil when none
