## The settings window of the Linux version (feeds, AI & rating, categories, FeedDaemon), built from plain GTK 4 widgets.
## It follows the desktop theme and is modal where the Windows version blocks its owner. The data handling is the shared
## one (ui/dialogkit.nim: SettingsServices, mergeDraft, cleanFeeds, ...). The advanced settings, the debug report and the
## message window live in their own modules; showMessageDialog / showDebugDialog are re-exported from here.

import std/[strutils, sequtils]
import gtk4
import config, i18n
import ai/aiservice
from fetcher import checkFeed, DefaultUserAgent
import ui/dialogkit
import ./[gtkwidgets, advanceddialog_gtk, messagedialogs_gtk]

export showMessageDialog, showDebugDialog

const
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]
  FeedCheckTimeoutSec = 10

# ---------------------------------------------------------------- settings window

type FeedRowWidgets = ref object
  box, enabled, name, url: pointer
  category: string
  refreshMinutes, weight: int   # per-feed options: no widgets on Linux, carried through unchanged

var gSettingsOpen: bool
var gPairTick: proc (): bool   ## the running "Request access…" poll; true = keep polling

proc pairTick(data: pointer): gboolean {.cdecl.} =
  discard data
  if gPairTick.isNil or not gPairTick():
    gPairTick = nil
    return FalseC
  TrueC

proc showSettingsDialog*(owner: pointer, services: SettingsServices) =
  if gSettingsOpen: return
  gSettingsOpen = true
  var draft = services.ai
  var keyShown = false
  let window = newWindow(tr("Settings"), 680, 600, owner, false)
  let content = vbox(8)
  margins(content, Pad)
  let notebook = gtk_notebook_new()
  gtk_widget_set_vexpand(notebook, TrueC)
  gtk_box_append(content, notebook)
  let status = newHelp("")
  proc setStatus(text: string) = gtk_label_set_text(status, text.cstring)

  # -- Feeds ---------------------------------------------------------------------------------------
  let feedsPage = vbox(8)
  margins(feedsPage, Pad)
  let feedList = vbox(4)
  let feedScroller = gtk_scrolled_window_new()
  gtk_scrolled_window_set_child(feedScroller, feedList)
  gtk_widget_set_vexpand(feedScroller, TrueC)
  gtk_box_append(feedsPage, feedScroller)
  var rows: seq[FeedRowWidgets]
  proc feedDefs(): seq[FeedDef] =
    for row in rows:
      result.add FeedDef(url: textOf(row.url), name: textOf(row.name), category: row.category, enabled: isActive(row.enabled),
                           refreshMinutes: row.refreshMinutes, weight: row.weight)
  proc addRowWidgets(feed: FeedDef, atTop = false) =
    let row = FeedRowWidgets(category: feed.category, refreshMinutes: feed.refreshMinutes, weight: feed.weight)
    row.box = hbox(6)
    row.enabled = newCheck("", feed.enabled)
    row.name = newEntry(feed.name)
    gtk_widget_set_hexpand(row.name, FalseC)
    gtk_widget_set_size_request(row.name, 160, -1)
    row.url = newEntry(feed.url)
    let delete = gtk_button_new_with_label("✕")
    gtk_box_append(row.box, row.enabled)
    gtk_box_append(row.box, row.name)
    gtk_box_append(row.box, row.url)
    gtk_box_append(row.box, delete)
    onClicked(delete, proc () =
      gtk_box_remove(feedList, row.box)
      rows.keepItIf(it != row))
    gtk_box_append(feedList, row.box)
    if atTop: rows.insert(row, 0) else: rows.add(row)
  for feed in services.feeds: addRowWidgets(feed)
  let addBox = hbox(8)
  let newUrl = newEntry("")
  gtk_entry_set_placeholder_text(newUrl, "https://")
  let addButton = gtk_button_new_with_label(tr("Add").cstring)
  gtk_box_append(addBox, newUrl)
  gtk_box_append(addBox, addButton)
  gtk_box_append(feedsPage, addBox)
  gtk_box_append(feedsPage, newHelp(tr("Address of an RSS/Atom feed, checked when added. Changes to the list apply with OK.")))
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
    addRowWidgets(added, atTop = false)
    gtk_editable_set_text(newUrl, "")
    setStatus(trf("Feed found (“{0}”) – applies with OK.", added.name))
  onClicked(addButton, proc () =
    let url = textOf(newUrl).strip()
    if url.len == 0: return
    if not addableUrl(url):
      setStatus(tr("Not a valid http(s) address – or the feed is already in the list."))
      return
    setStatus(tr("Checking feed …"))
    # let the status text appear before the request blocks
    gActions.add proc () = finishAddFeed(url)
    proc later(data: pointer): gboolean {.cdecl.} =
      gActions[cast[int](data)]()
      FalseC
    discard g_idle_add(later, cast[pointer](gActions.high)))
  discard gtk_notebook_append_page(notebook, feedsPage, gtk_label_new("Feeds"))

  # -- AI & rating ---------------------------------------------------------------------------------
  var aiForm = newForm()
  let provider = newDropDown(providers(), providerIndexFor(draft.enabled, draft.baseUrl))
  let baseUrl = newEntry(draft.baseUrl)
  proc syncBaseUrl() =
    gtk_widget_set_sensitive(baseUrl, if selectedOf(provider) == 2: TrueC else: FalseC)
  syncBaseUrl()
  discard g_signal_connect_data(provider, "notify::selected", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add proc () =
    if selectedOf(provider) == 1: gtk_editable_set_text(baseUrl, DefaultBaseUrl.cstring)   # "OpenAI": the official endpoint
    syncBaseUrl()
  aiForm.addRow(tr("Provider"), provider)
  aiForm.addRow(tr("URL"), baseUrl)
  let apiKey = newEntry(draft.apiKey, password = true)
  let keyToggle = gtk_button_new_with_label(tr("Show").cstring)
  onClicked(keyToggle, proc () =
    keyShown = not keyShown
    gtk_entry_set_visibility(apiKey, if keyShown: TrueC else: FalseC)
    gtk_button_set_label(keyToggle, (if keyShown: tr("Hide") else: tr("Show")).cstring))
  let keyBox = hbox(6)
  gtk_box_append(keyBox, apiKey)
  gtk_box_append(keyBox, keyToggle)
  aiForm.addRow(tr("API key"), keyBox, tr("Leave empty to use the environment variable OPENAI_API_KEY"))
  let model = newEntry(draft.model)
  let presets = newDropDown(@Models, -1)
  discard g_signal_connect_data(presets, "notify::selected", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add proc () =
    let index = selectedOf(presets)
    if index >= 0 and index < Models.len: gtk_editable_set_text(model, Models[index].cstring)
  let modelBox = hbox(6)
  gtk_box_append(modelBox, model)
  gtk_box_append(modelBox, presets)
  aiForm.addRow(tr("Model"), modelBox)
  let interests = newMultiLine(draft.interests, 70)
  aiForm.addRow(tr("Interests"), interests.scroller, tr("e.g. energy transition, public transport. Matching stories are rated higher."))
  let minScoreSpin = newSpin(0, 10, clamp(draft.minScore, 0, 10))
  let minBox = hbox(8)
  gtk_box_append(minBox, minScoreSpin)
  gtk_box_append(minBox, newHelp(tr("0 = show all")))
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
  let testButton = gtk_button_new_with_label(tr("Test connection").cstring)
  gtk_widget_set_halign(testButton, GtkAlignEnd)
  onClicked(testButton, proc () =
    let aiSettings = currentSettings()
    if effectiveApiKey(AiSettings(apiKey: aiSettings.apiKey)).len == 0:
      setStatus(tr("No API key given.")); return
    setStatus(tr("Testing …"))
    gActions.add proc () =
      var probe = aiSettings
      probe.enabled = true
      probe.timeoutSec = 20
      let sample = @[AiItem(id: 1, source: "Test", title: tr("New law on the energy transition passed"),
                            snippet: tr("Parliament passed a comprehensive package today.")),
                     AiItem(id: 2, source: "Test", title: tr("Local club celebrates anniversary"), snippet: "")]
      let outcome = rateBatch(probe, sample, services.categories, promptTexts())
      setStatus(if outcome.ok: tr("Connection OK – the model answers.") else: tr("Error: ") & outcome.error)
    proc later(data: pointer): gboolean {.cdecl.} =
      gActions[cast[int](data)]()
      FalseC
    discard g_idle_add(later, cast[pointer](gActions.high)))
  aiForm.addWide(testButton)
  proc syncAiFields() =   # "No AI": key, model and the test are unused (the values stay for switching back)
    let on = if selectedOf(provider) != 0: TrueC else: FalseC
    for widget in [keyBox, modelBox, testButton]: gtk_widget_set_sensitive(widget, on)
  syncAiFields()
  discard g_signal_connect_data(provider, "notify::selected", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add syncAiFields
  discard gtk_notebook_append_page(notebook, aiForm.grid, gtk_label_new(tr("AI & rating").cstring))

  # -- Categories ----------------------------------------------------------------------------------
  var categoryForm = newForm()
  categoryForm.addWide(newHeading(tr("Preferred categories")))
  categoryForm.addWide(newHelp(tr("one per line · always first, +1 score · the AI fills the free tab places (at most 8)")))
  categoryForm.addWide(preferred.scroller)
  categoryForm.addWide(newHeading(tr("Show less often")))
  categoryForm.addWide(newHelp(tr("one per line · the opposite: -1 score")))
  categoryForm.addWide(avoided.scroller)
  categoryForm.addWide(newHeading(tr("Exclude")))
  categoryForm.addWide(newHelp(tr("one per line · category or keyword in the title (e.g. Sport, Football): hidden, not sent to the AI")))
  categoryForm.addWide(excluded.scroller)
  discard gtk_notebook_append_page(notebook, categoryForm.grid, gtk_label_new(tr("Categories").cstring))

  # -- FeedDaemon ----------------------------------------------------------------------------------
  var daemonForm = newForm()
  var localFound = false
  let localState = newLabel("")
  let useLocal = newCheck(tr("Use the local FeedDaemon"), services.daemon.initial.useLocal)
  let useRemote = newCheck(tr("Connect to an external FeedDaemon"), services.daemon.initial.useRemote)
  let daemonUrl = newEntry(services.daemon.initial.url)
  let daemonToken = newEntry(services.daemon.initial.token, password = true)
  let insecure = newCheck(tr("Ignore certificate errors (self-signed https)"), services.daemon.initial.insecure)
  let testResult = newLabel("", wrap = true)
  proc probeLocal() =
    localFound = not services.daemon.localFound.isNil and services.daemon.localFound()
    gtk_label_set_text(localState, (if localFound: tr("A local FeedDaemon was found.") else: tr("No local FeedDaemon found.")).cstring)
    gtk_widget_set_sensitive(useLocal, if localFound: TrueC else: FalseC)
    if not localFound: gtk_check_button_set_active(useLocal, FalseC)
  probeLocal()
  let searchAgain = gtk_button_new_with_label(tr("Search again").cstring)
  onClicked(searchAgain, probeLocal)
  let localBox = hbox(8)
  gtk_box_append(localBox, localState)
  gtk_box_append(localBox, searchAgain)
  daemonForm.addWide(localBox)
  daemonForm.addWide(useLocal)
  daemonForm.addWide(newHelp(tr("The daemon fetches the feeds for all programs; the board only reads the result.")))
  daemonForm.addWide(useRemote)
  onToggled(useLocal, proc () = (if isActive(useLocal): gtk_check_button_set_active(useRemote, FalseC)))
  onToggled(useRemote, proc () = (if isActive(useRemote): gtk_check_button_set_active(useLocal, FalseC)))
  daemonForm.addRow(tr("Address"), daemonUrl, tr("e.g. http://server:8765 – over the internet use https or a VPN/SSH tunnel."))
  let tokenToggle = gtk_button_new_with_label(tr("Show").cstring)
  var tokenShown = false
  onClicked(tokenToggle, proc () =
    tokenShown = not tokenShown
    gtk_entry_set_visibility(daemonToken, if tokenShown: TrueC else: FalseC)
    gtk_button_set_label(tokenToggle, (if tokenShown: tr("Hide") else: tr("Show")).cstring))
  let requestAccess = gtk_button_new_with_label(tr("Request access…").cstring)
  let tokenBox = hbox(6)
  gtk_box_append(tokenBox, daemonToken)
  gtk_box_append(tokenBox, tokenToggle)
  gtk_box_append(tokenBox, requestAccess)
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
      gtk_label_set_text(testResult, ("✗ " & tr("Enter the address of the external FeedDaemon.")).cstring)
      return
    let url = normalizeDaemonUrl(choice.url)
    let started = services.daemon.requestAccess(url, choice.insecure)
    if started.error.len > 0:
      gtk_label_set_text(testResult, ("✗ " & trf("Connection failed: {0}", started.error)).cstring)
      return
    gtk_label_set_text(testResult, trf("Code {0}: allow this request on the server (feeddaemonctl). Waiting …", started.code).cstring)
    gtk_widget_set_sensitive(requestAccess, FalseC)
    # shortcut: polls on the UI thread like "Test connection" (fast on a LAN), a stalled server freezes the window for the HTTP timeout
    gPairTick = proc (): bool =
      let check = services.daemon.checkAccess(url, choice.insecure, started.requestId)
      if check.state in ["pending", "error"]: return true
      case check.state
      of "approved":
        gtk_editable_set_text(daemonToken, check.token.cstring)
        gtk_check_button_set_active(useRemote, TrueC)
        gtk_label_set_text(testResult, ("✓ " & tr("Access granted. Click OK to save.")).cstring)
      of "denied": gtk_label_set_text(testResult, ("✗ " & tr("The request was denied on the server.")).cstring)
      else: gtk_label_set_text(testResult, ("✗ " & tr("The request expired. Ask again.")).cstring)
      gtk_widget_set_sensitive(requestAccess, TrueC)
      false
    discard g_timeout_add(2000, pairTick, nil))
  let daemonTest = gtk_button_new_with_label(tr("Test connection").cstring)
  gtk_widget_set_halign(daemonTest, GtkAlignStart)
  onClicked(daemonTest, proc () =
    gtk_label_set_text(testResult, "")
    setStatus(tr("Testing …"))
    gActions.add proc () =
      let choice = daemonChoice()
      if choice.url.len == 0 or services.daemon.testRemote.isNil:
        gtk_label_set_text(testResult, ("✗ " & tr("Enter the address of the external FeedDaemon.")).cstring)
        setStatus(""); return
      let reason = services.daemon.testRemote(normalizeDaemonUrl(choice.url), choice.token, choice.insecure)
      gtk_label_set_text(testResult, (if reason.len == 0: "✓ " & tr("Connection ok.") else: "✗ " & trf("Connection failed: {0}", reason)).cstring)
      setStatus("")
    proc later(data: pointer): gboolean {.cdecl.} =
      gActions[cast[int](data)]()
      FalseC
    discard g_idle_add(later, cast[pointer](gActions.high)))
  daemonForm.addWide(daemonTest)
  daemonForm.addWide(testResult)
  discard gtk_notebook_append_page(notebook, daemonForm.grid, gtk_label_new(tr("FeedDaemon").cstring))

  # -- footer --------------------------------------------------------------------------------------
  gtk_box_append(content, status)
  let footer = hbox(8)
  let advanced = gtk_button_new_with_label(tr("Advanced settings…").cstring)
  onClicked(advanced, proc () =
    showAdvancedDialog(window, currentSettings(), services, proc (updated: AiSettings) =
      draft.baseUrl = updated.baseUrl
      draft.reasoning = updated.reasoning
      draft.maxAgeHours = updated.maxAgeHours
      draft.maxBatch = updated.maxBatch
      draft.snippetChars = updated.snippetChars
      gtk_editable_set_text(baseUrl, draft.baseUrl.cstring)
      gtk_drop_down_set_selected(provider, providerIndexFor(selectedOf(provider) != 0, draft.baseUrl).cuint)))
  let debug = gtk_button_new_with_label("Debug")
  onClicked(debug, proc () = (if not services.getDebug.isNil: showDebugDialog(window, services.getDebug())))
  gtk_box_append(footer, advanced)
  gtk_box_append(footer, debug)
  let footerSpace = gtk_label_new("")
  gtk_widget_set_hexpand(footerSpace, TrueC)
  gtk_box_append(footer, footerSpace)
  let cancel = gtk_button_new_with_label(tr("Cancel").cstring)
  let ok = gtk_button_new_with_label("OK")
  gtk_widget_add_css_class(ok, "suggested-action")
  gtk_box_append(footer, cancel)
  gtk_box_append(footer, ok)
  gtk_box_append(content, footer)
  onClicked(cancel, proc () = gtk_window_destroy(window))
  onClicked(ok, proc () =
    let feeds = cleanFeeds(feedDefs())
    if feeds.len == 0:
      setStatus(tr("At least one valid feed is needed (tab “Feeds”)."))
    else:
      if not services.onSave.isNil: services.onSave(currentSettings())
      if not services.daemon.onSave.isNil: services.daemon.onSave(daemonChoice())
      if feeds != services.feeds and not services.onSaveFeeds.isNil: services.onSaveFeeds(feeds)
      gtk_window_destroy(window))
  gtk_window_set_child(window, content)
  proc closed(widget: pointer, data: pointer) {.cdecl.} =
    discard widget; discard data
    gSettingsOpen = false
    gPairTick = nil   # a running access request stops with its window
  connect(window, "destroy", closed)
  gtk_window_present(window)
