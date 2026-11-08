## The feed list dialog of PaperRadar and PaperDesk: the feed editor every program of the repository shares
## (glassui/feededitor, inside glassui/settingswindow), wired to this program's database, `feeds.txt` and the feed daemon.
## Only the programs import this module (it pulls in ImGui and DirectX 11); `host.nim` and the tests do not.
##
##   showFeedSettings(window, onSaved = reload)    # returns at once; OK applies the list, then calls onSaved
import winim/lean
import glassui/settingswindow
import feedlink
import appinfo, config, ingest, host

var
  gWindow: SettingsWindow
  gOpen: bool

proc feedDialogWindow*(): HWND = (if gOpen: gWindow.dialog.hwnd else: HWND(0))
  ## For the self test (screenshot, closing).

proc texts(): FeedTexts =
  result = defaultFeedTexts()
  if not german: return
  result = FeedTexts(noValidFeed: "Unter dieser Adresse gibt es keinen gültigen RSS/Atom-Feed.",
                     noConnection: "Keine Verbindung – Adresse oder Netzwerk prüfen.",
                     notFound: "Nicht gefunden (404).", serverAnswers: "Der Server antwortet mit {0}.",
                     couldNotCheck: "Der Feed konnte nicht geprüft werden.", errorPrefix: "Fehler: ",
                     notAdded: "Feed nicht hinzugefügt",
                     invalidOrDuplicate: "Keine gültige http(s)-Adresse – oder der Feed steht schon in der Liste.",
                     checking: "Feed wird geprüft …", found: "Feed gefunden („{0}“) – gilt mit OK.",
                     noFeeds: "Keine Feeds – mindestens einer wird gebraucht.", add: "Hinzufügen",
                     addHelp: "Adresse eines RSS/Atom-Feeds, wird beim Hinzufügen geprüft. Änderungen gelten mit OK.",
                     importOpml: "OPML importieren …", exportOpml: "OPML exportieren …",
                     imported: "{0} Feeds importiert – gilt mit OK.", nothingImported: "Keine neuen Feeds in dieser Datei.",
                     exported: "{0} Feeds exportiert.", fileFailed: "Die Datei konnte nicht gelesen oder geschrieben werden: ")

proc showFeedSettings*(owner: HWND, onSaved: proc ()) =
  ## Non-blocking (modal for the main window). With OK the database, feeds.txt and the daemon get the new list and
  ## the new feeds are fetched; Cancel changes nothing.
  if gOpen:
    discard SetForegroundWindow(gWindow.dialog.hwnd)
    return
  gOpen = true
  var spec = initSettingsSpec("Feeds", 760, 560)
  spec.blocksOwner = true
  if german: (spec.okText = "OK"; spec.cancelText = "Abbrechen")
  spec.feeds = feedRows()
  spec.feedTexts = texts()
  spec.userAgent = appInfo().userAgent
  spec.noFeedsMessage = if german: "Mindestens ein gültiger Feed wird gebraucht." else: "At least one valid feed is needed."
  spec.idleStatus = if german: "Feeds an- oder ausschalten, löschen oder per Adresse hinzufügen."
                    else: "Switch feeds on or off, delete them, or add one by its address."
  spec.onOk = proc (feeds: seq[FeedRow], feedsChanged: bool): string =
    if feedsChanged and feeds.len > 0 and applyFeedRows(feeds) and onSaved != nil: onSaved()
    ""
  spec.onClosed = proc (accepted: bool) = gOpen = false
  gWindow = openSettingsWindow(owner, spec)
