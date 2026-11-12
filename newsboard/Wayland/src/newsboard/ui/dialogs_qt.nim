## The settings window of the Wayland version (feeds, AI & rating, categories, FeedDaemon) from Qt widgets, the twin
## of the GTK one: it follows the desktop theme, the data handling is the shared one (ui/dialogkit.nim:
## SettingsServices, mergeDraft, cleanFeeds, ...). The advanced settings, the debug report and the message window live
## in their own modules; showMessageDialog / showDebugDialog are re-exported from here.

import std/[strutils, sequtils]
import config, i18n
import ai/aiservice
from fetcher import checkFeed, DefaultUserAgent
import ui/dialogkit
import qtwidgets
import ./[advanceddialog_qt, messagedialogs_qt]

export showMessageDialog, showDebugDialog

const
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]
  FeedCheckTimeoutSec = 10

type FeedRowWidgets = ref object
  box, enabled, name, url: Widget
  category: string
  refreshMinutes, weight: int   # per-feed options: no widgets here, carried through unchanged

var gSettingsOpen: bool

proc showSettingsDialog*(owner: Widget, services: SettingsServices) =
  if gSettingsOpen: return
  gSettingsOpen = true
  var draft = services.ai
  var keyShown = false
  let window = newWindow(tr("Settings"), 720, 620, owner, false)
  let content = vbox(8)
  margins(content, Pad)
  let notebook = newNotebook()
  expand(notebook, true, true)
  append(content, notebook)
  let status = newHelp("")
  proc setStatus(text: string) = setText(status, text)

  # -- Feeds ---------------------------------------------------------------------------------------
  let feedsPage = vbox(8)
  margins(feedsPage, Pad)
  let feedList = vbox(4)
  let feedHolder = vbox(0)      # the rows at the top, the free space below them
  append(feedHolder, feedList)
  appendStretch(feedHolder)
  let feedScroller = newScroller(feedHolder)
  expand(feedScroller, true, true)
  append(feedsPage, feedScroller)
  var rows: seq[FeedRowWidgets]
  proc feedDefs(): seq[FeedDef] =
    for row in rows:
      result.add FeedDef(url: textOf(row.url), name: textOf(row.name), category: row.category, enabled: isActive(row.enabled),
                         refreshMinutes: row.refreshMinutes, weight: row.weight)
  proc addRowWidgets(feed: FeedDef) =
    let row = FeedRowWidgets(category: feed.category, refreshMinutes: feed.refreshMinutes, weight: feed.weight)
    row.box = hbox(6)
    row.enabled = newCheck("", feed.enabled)
    row.name = newEntry(feed.name)
    setMinWidth(row.name, 170)
    expand(row.name, false)
    row.url = newEntry(feed.url)
    expand(row.url)
    let delete = newButton("✕")
    append(row.box, row.enabled)
    append(row.box, row.name)
    append(row.box, row.url)
    append(row.box, delete)
    onClicked(delete, proc () =
      remove(feedList, row.box)
      rows.keepItIf(it != row))
    append(feedList, row.box)
    rows.add(row)
  for feed in services.feeds: addRowWidgets(feed)
  let addBox = hbox(8)
  let newUrl = newEntry("")
  setPlaceholder(newUrl, "https://")
  expand(newUrl)
  let addButton = newButton(tr("Add"))
  append(addBox, newUrl)
  append(addBox, addButton)
  append(feedsPage, addBox)
  append(feedsPage, newHelp(tr("Address of an RSS/Atom feed, checked when added. Changes to the list apply with OK.")))
  proc addableUrl(url: string): bool =
    ## Form and duplicate check (no network): a valid http(s) address that is not in the list yet.
    let before = cleanFeeds(feedDefs()).len
    var candidate = feedDefs()
    candidate.add(FeedDef(url: url, enabled: true))
    cleanFeeds(candidate).len > before
  proc finishAddFeed(url: string) =
    ## Only a feed that answers and parses is added, named after the feed's own title when it has one.
    let outcome = checkFeed(url, FeedCheckTimeoutSec, DefaultUserAgent, "")
    let problem = feedCheckMessage(outcome.status)
    if problem.len > 0:
      setStatus("")
      showMessageDialog(window, tr("Feed not added"), problem, url)   # not just the status line: it must not be overlooked
      return
    let before = cleanFeeds(feedDefs()).len
    var candidate = feedDefs()
    candidate.add(FeedDef(url: url, name: outcome.title.splitWhitespace().join(" "), enabled: true))
    let cleaned = cleanFeeds(candidate)
    if cleaned.len <= before:   # not addable after all (e.g. a duplicate)
      setStatus(tr("Not a valid http(s) address – or the feed is already in the list."))
      return
    let added = cleaned[^1]
    addRowWidgets(added)
    setText(newUrl, "")
    setStatus(trf("Feed found (“{0}”) – applies with OK.", added.name))
  proc startAdd() =
    let url = textOf(newUrl).strip()
    if url.len == 0: return
    if not addableUrl(url):
      setStatus(tr("Not a valid http(s) address – or the feed is already in the list."))
      return
    setStatus(tr("Checking feed …"))
    runLater(proc () = finishAddFeed(url))   # let the status text appear before the request blocks
  onClicked(addButton, startAdd)
  onReturn(newUrl, startAdd)
  addPage(notebook, feedsPage, "Feeds")

  # -- AI & rating ---------------------------------------------------------------------------------
  var aiForm = newForm()
  let provider = newDropDown(providers(), providerIndexFor(draft.enabled, draft.baseUrl))
  let baseUrl = newEntry(draft.baseUrl)
  proc syncBaseUrl() = setSensitive(baseUrl, selectedOf(provider) == 2)
  syncBaseUrl()
  onSelected(provider, proc () =
    if selectedOf(provider) == 1: setText(baseUrl, DefaultBaseUrl)   # "OpenAI": the official endpoint
    syncBaseUrl())
  aiForm.addRow(tr("Provider"), provider)
  aiForm.addRow(tr("URL"), baseUrl)
  let apiKey = newEntry(draft.apiKey, password = true)
  let keyToggle = newButton(tr("Show"))
  onClicked(keyToggle, proc () =
    keyShown = not keyShown
    showText(apiKey, keyShown)
    setText(keyToggle, if keyShown: tr("Hide") else: tr("Show")))
  let keyBox = hbox(6)
  append(keyBox, apiKey)
  append(keyBox, keyToggle)
  aiForm.addRow(tr("API key"), keyBox, tr("Leave empty to use the environment variable OPENAI_API_KEY"))
  let model = newEntry(draft.model)
  let presets = newDropDown(@Models, -1)
  onSelected(presets, proc () =
    let index = selectedOf(presets)
    if index >= 0 and index < Models.len: setText(model, Models[index]))
  let modelBox = hbox(6)
  append(modelBox, model)
  append(modelBox, presets)
  aiForm.addRow(tr("Model"), modelBox)
  let interests = newMultiLine(draft.interests, 70)
  aiForm.addRow(tr("Interests"), interests, tr("e.g. energy transition, public transport. Matching stories are rated higher."))
  let minScoreSpin = newSpin(0, 10, clamp(draft.minScore, 0, 10))
  let minBox = hbox(8)
  append(minBox, minScoreSpin)
  append(minBox, newHelp(tr("0 = show all")))
  appendStretch(minBox)
  aiForm.addRow(tr("Minimum score"), minBox)
  let useClicks = newCheck(tr("Take my clicks into account"), draft.useClicks)
  aiForm.addRow(tr("Options"), useClicks)
  let preferred = newMultiLine(draft.preferredCategories.join("\n"), 60)
  let avoided = newMultiLine(draft.avoidedCategories.join("\n"), 60)
  let excluded = newMultiLine(draft.excludedTerms.join("\n"), 60)
  proc mainValues(): MainValues =
    MainValues(enabled: selectedOf(provider) != 0, useClicks: isActive(useClicks), apiKey: textOf(apiKey).strip(),
               baseUrl: textOf(baseUrl).strip(),
               model: textOf(model).strip(), interests: textOf(interests).strip(), minScore: spinValue(minScoreSpin),
               preferredCategories: textOf(preferred).splitLines(), avoidedCategories: textOf(avoided).splitLines(),
               excludedTerms: textOf(excluded).splitLines())   # cleaned up by the caller
  proc currentSettings(): AiSettings = mergeDraft(draft, mainValues())
  let testButton = newButton(tr("Test connection"))
  onClicked(testButton, proc () =
    let aiSettings = currentSettings()
    if effectiveApiKey(AiSettings(apiKey: aiSettings.apiKey)).len == 0:
      setStatus(tr("No API key given.")); return
    setStatus(tr("Testing …"))
    runLater(proc () =
      var probe = aiSettings
      probe.enabled = true
      probe.timeoutSec = 20
      let sample = @[AiItem(id: 1, source: "Test", title: tr("New law on the energy transition passed"),
                            snippet: tr("Parliament passed a comprehensive package today.")),
                     AiItem(id: 2, source: "Test", title: tr("Local club celebrates anniversary"), snippet: "")]
      let outcome = rateBatch(probe, sample, services.categories, promptTexts())
      setStatus(if outcome.ok: tr("Connection OK – the model answers.") else: tr("Error: ") & outcome.error)))
  let testBox = hbox(8)
  appendStretch(testBox)
  append(testBox, testButton)
  aiForm.addWide(testBox)
  proc syncAiFields() =   # "No AI": key, model and the test are unused (the values stay for switching back)
    let on = selectedOf(provider) != 0
    for widget in [keyBox, modelBox, testButton]: setSensitive(widget, on)
  syncAiFields()
  onSelected(provider, syncAiFields)
  aiForm.finish()
  addPage(notebook, aiForm.grid, tr("AI & rating"))

  # -- Categories ----------------------------------------------------------------------------------
  var categoryForm = newForm()
  categoryForm.addWide(newHeading(tr("Preferred categories")))
  categoryForm.addWide(newHelp(tr("one per line · always first, +1 score · the AI fills the free tab places (at most 8)")))
  categoryForm.addWide(preferred)
  categoryForm.addWide(newHeading(tr("Show less often")))
  categoryForm.addWide(newHelp(tr("one per line · the opposite: -1 score")))
  categoryForm.addWide(avoided)
  categoryForm.addWide(newHeading(tr("Exclude")))
  categoryForm.addWide(newHelp(tr("one per line · category or keyword in the title (e.g. Sport, Football): hidden, not sent to the AI")))
  categoryForm.addWide(excluded)
  addPage(notebook, categoryForm.grid, tr("Categories"))

  # -- FeedDaemon ----------------------------------------------------------------------------------
  var daemonForm = newForm()
  var localFound = false
  var pairTimer: Repeat
  let localState = newLabel("")
  let useLocal = newCheck(tr("Use the local FeedDaemon"), services.daemon.initial.useLocal)
  let useRemote = newCheck(tr("Connect to an external FeedDaemon"), services.daemon.initial.useRemote)
  let daemonUrl = newEntry(services.daemon.initial.url)
  let daemonToken = newEntry(services.daemon.initial.token, password = true)
  let insecure = newCheck(tr("Ignore certificate errors (self-signed https)"), services.daemon.initial.insecure)
  let testResult = newLabel("", wrap = true)
  proc probeLocal() =
    localFound = not services.daemon.localFound.isNil and services.daemon.localFound()
    setText(localState, if localFound: tr("A local FeedDaemon was found.") else: tr("No local FeedDaemon found."))
    setSensitive(useLocal, localFound)
    if not localFound: setActive(useLocal, false)
  probeLocal()
  let searchAgain = newButton(tr("Search again"))
  onClicked(searchAgain, probeLocal)
  let localBox = hbox(8)
  append(localBox, localState)
  append(localBox, searchAgain)
  appendStretch(localBox)
  daemonForm.addWide(localBox)
  daemonForm.addWide(useLocal)
  daemonForm.addWide(newHelp(tr("The daemon fetches the feeds for all programs; the board only reads the result.")))
  daemonForm.addWide(useRemote)
  onToggled(useLocal, proc () = (if isActive(useLocal): setActive(useRemote, false)))
  onToggled(useRemote, proc () = (if isActive(useRemote): setActive(useLocal, false)))
  daemonForm.addRow(tr("Address"), daemonUrl, tr("e.g. http://server:8765 – over the internet use https or a VPN/SSH tunnel."))
  let tokenToggle = newButton(tr("Show"))
  var tokenShown = false
  onClicked(tokenToggle, proc () =
    tokenShown = not tokenShown
    showText(daemonToken, tokenShown)
    setText(tokenToggle, if tokenShown: tr("Hide") else: tr("Show")))
  let requestAccess = newButton(tr("Request access…"))
  let tokenBox = hbox(6)
  append(tokenBox, daemonToken)
  append(tokenBox, tokenToggle)
  append(tokenBox, requestAccess)
  daemonForm.addRow(tr("Token"), tokenBox,
                    tr("“Request access…” asks the server; allow it there in feeddaemonctl. Or create one with: feeddaemon token create newsboard"))
  daemonForm.addWide(insecure)
  proc daemonChoice(): DaemonChoice =
    ## What the tab currently says. A section that is not shown cannot be on.
    DaemonChoice(useLocal: isActive(useLocal) and localFound, useRemote: isActive(useRemote), insecure: isActive(insecure),
                 url: textOf(daemonUrl).strip(), token: textOf(daemonToken).strip())
  onClicked(requestAccess, proc () =
    let choice = daemonChoice()
    if choice.url.len == 0 or services.daemon.requestAccess.isNil:
      setText(testResult, "✗ " & tr("Enter the address of the external FeedDaemon."))
      return
    let url = normalizeDaemonUrl(choice.url)
    let started = services.daemon.requestAccess(url, choice.insecure)
    if started.error.len > 0:
      setText(testResult, "✗ " & trf("Connection failed: {0}", started.error))
      return
    setText(testResult, trf("Code {0}: allow this request on the server (feeddaemonctl). Waiting …", started.code))
    setSensitive(requestAccess, false)
    # shortcut: polls on the UI thread like "Test connection" (fast on a LAN), a stalled server freezes the window for the HTTP timeout
    pairTimer = every(window, 2000, proc () =
      let check = services.daemon.checkAccess(url, choice.insecure, started.requestId)
      if check.state in ["pending", "error"]: return
      case check.state
      of "approved":
        setText(daemonToken, check.token)
        setActive(useRemote, true)
        setText(testResult, "✓ " & tr("Access granted. Click OK to save."))
      of "denied": setText(testResult, "✗ " & tr("The request was denied on the server."))
      else: setText(testResult, "✗ " & tr("The request expired. Ask again."))
      setSensitive(requestAccess, true)
      stop(pairTimer)))
  let daemonTest = newButton(tr("Test connection"))
  onClicked(daemonTest, proc () =
    setText(testResult, "")
    setStatus(tr("Testing …"))
    runLater(proc () =
      let choice = daemonChoice()
      if choice.url.len == 0 or services.daemon.testRemote.isNil:
        setText(testResult, "✗ " & tr("Enter the address of the external FeedDaemon."))
        setStatus(""); return
      let reason = services.daemon.testRemote(normalizeDaemonUrl(choice.url), choice.token, choice.insecure)
      setText(testResult, if reason.len == 0: "✓ " & tr("Connection ok.") else: "✗ " & trf("Connection failed: {0}", reason))
      setStatus("")))
  let daemonTestBox = hbox(8)
  append(daemonTestBox, daemonTest)
  appendStretch(daemonTestBox)
  daemonForm.addWide(daemonTestBox)
  daemonForm.addWide(testResult)
  daemonForm.finish()
  addPage(notebook, daemonForm.grid, tr("FeedDaemon"))

  # -- footer --------------------------------------------------------------------------------------
  append(content, status)
  let footer = hbox(8)
  let advanced = newButton(tr("Advanced settings…"))
  onClicked(advanced, proc () =
    showAdvancedDialog(window, currentSettings(), services, proc (updated: AiSettings) =
      draft.baseUrl = updated.baseUrl
      draft.reasoning = updated.reasoning
      draft.maxAgeHours = updated.maxAgeHours
      draft.maxBatch = updated.maxBatch
      draft.snippetChars = updated.snippetChars
      setText(baseUrl, draft.baseUrl)
      select(provider, providerIndexFor(selectedOf(provider) != 0, draft.baseUrl))))
  let debug = newButton("Debug")
  onClicked(debug, proc () = (if not services.getDebug.isNil: showDebugDialog(window, services.getDebug())))
  append(footer, advanced)
  append(footer, debug)
  appendStretch(footer)
  let cancel = newButton(tr("Cancel"))
  let ok = newButton("OK")
  makeDefault(ok)
  append(footer, cancel)
  append(footer, ok)
  append(content, footer)
  onClicked(cancel, proc () = close(window))
  onClicked(ok, proc () =
    let feeds = cleanFeeds(feedDefs())
    if feeds.len == 0:
      setStatus(tr("At least one valid feed is needed (tab “Feeds”)."))
    else:
      if not services.onSave.isNil: services.onSave(currentSettings())
      if not services.daemon.onSave.isNil: services.daemon.onSave(daemonChoice())
      if feeds != services.feeds and not services.onSaveFeeds.isNil: services.onSaveFeeds(feeds)
      close(window))
  setChild(window, content)
  onDestroyed(window, proc () = gSettingsOpen = false)   # a running access request stops with its window (its timer belongs to it)
  present(window)
