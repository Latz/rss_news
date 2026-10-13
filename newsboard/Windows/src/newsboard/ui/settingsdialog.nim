## Settings window (opened by the gear icon), three tabs: the feed list, the AI options (provider, on/off, API key, model,
## interests, minimum score, clicks) and the reader's preferred categories. Rarely used options live in
## the "Erweiterte Einstellungen" window (advanceddialog.nim).
## The window works on a draft of the settings: the advanced window applies into it, and only OK here
## hands it to `onSave`; Cancel drops everything. Drawn in the glass style of the main window
## (glassdialog.nim).

import std/strutils
import winim/lean
import newsboard/config, newsboard/model, newsboard/i18n
import newsboard/ai/aiservice
from newsboard/fetcher import checkFeed
from newsboard/fetcher import DefaultUserAgent
import newsboard/ui/dialogkit
import ./advanceddialog, ./debugdialog, ./messagedialog, ./glassdialog, ./imguilite

const
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]
  ClientWidth = 640'i32
  ClientHeight = 530'i32
  TabBarY = 50'f32
  ContentY = 88'f32          # the card under the tab bar
  ContentWidth = ClientWidth.float32 - 28
  ContentHeight = 364'f32
  StatusY = ContentY + ContentHeight + 8
  FieldX = 130'f32           # fields inside a card (card-local), labels at 14
  FieldWidth = ContentWidth - FieldX - 14
  CheckIcon = "\xEE\x9C\xBE"   # U+E73E (check mark)
  CrossIcon = "\xEE\x9C\x91"   # U+E711 (cancel cross)
  ShowIcon = "\xEE\x9E\xB3"   # Segoe MDL2 Assets U+E7B3 (eye): click to show the token
  HideIcon = "\xEE\xB4\x9A"   # U+ED1A (eye crossed out): click to hide it
  FeedFieldCapacity = 512    # bytes of a feed row's name / URL field

type FeedRow = object
  enabled: bool
  name, url: string          # fixed-size edit buffers
  category: string           # not shown, kept as it is in feeds.json

var
  gDialog: GlassDialog
  gOpen: bool
  gDraft: AiSettings         # the settings being edited (initial values + what the advanced window applied)
  gKeyShown: bool            # the API key in plain text (display only, never saved)
  gSave: proc (ai: AiSettings)
  gClearClicks: proc (): int
  gRerate: proc (ai: AiSettings): int
  gGetTopics: proc (): TopicHints
  gResetTopics: proc ()
  gCategories: seq[string]
  # the fields (text ones are fixed-size buffers, see imguilite.toBuffer)
  gProvider: int
  gEnabled, gUseClicks: bool
  gKey, gModel, gInterests, gPreferred, gAvoided, gExcluded: string
  gMinScore: int
  gStatus: string
  gRows: seq[FeedRow]        # the feed list being edited
  gOriginalFeeds: seq[FeedDef]
  gNewUrl: string
  gSaveFeeds: proc (feeds: seq[FeedDef])
  gGetDebug: proc (): string
  gGetOpacity: proc (): int
  gOnOpacity: proc (percent: int, save: bool)
  gGetTheme: proc (): int
  gOnTheme: proc (mode: int, save: bool)
  gGetLanguage: proc (): string
  gOnLanguage: proc (code: string, save: bool)
  gGetTuning: proc (): Tuning
  gOnTuning: proc (tuning: Tuning)
  gDaemon: DaemonHooks
  gLocalFound: bool          # the FeedDaemon tab: a local daemon answered when the window opened / on "Search again"
  gUseLocal, gUseRemote, gInsecure: bool
  gDaemonUrl, gDaemonToken: string   # fixed-size edit buffers
  gTokenShown: bool          # the daemon token in plain text (display only)
  gTestResult: string        # outcome of "Test connection", shown in colour next to the button ("" = none yet)
  gTestOk: bool

proc mainValues(): MainValues =
  MainValues(enabled: gEnabled, useClicks: gUseClicks, apiKey: fromBuffer(gKey).strip(),
             model: fromBuffer(gModel).strip(), interests: fromBuffer(gInterests).strip(), minScore: gMinScore,
             preferredCategories: fromBuffer(gPreferred).splitLines(),
             avoidedCategories: fromBuffer(gAvoided).splitLines(),
             excludedTerms: fromBuffer(gExcluded).splitLines())   # cleaned up by the caller

proc currentSettings(): AiSettings = mergeDraft(gDraft, mainValues())

proc runTest() =
  let aiSettings = currentSettings()
  if effectiveApiKey(AiSettings(apiKey: aiSettings.apiKey)).len == 0:
    gStatus = tr("No API key given."); return
  let previousCursor = SetCursor(LoadCursorW(HINSTANCE(0), IDC_WAIT))
  var probe = aiSettings
  probe.enabled = true
  probe.timeoutSec = 20
  let sample = @[AiItem(id: 1, source: "Test", title: tr("New law on the energy transition passed"),
                        snippet: tr("Parliament passed a comprehensive package today.")),
                 AiItem(id: 2, source: "Test", title: tr("Local club celebrates anniversary"), snippet: "")]
  let outcome = rateBatch(probe, sample, gCategories, promptTexts())
  discard SetCursor(previousCursor)
  gStatus = if outcome.ok: tr("Connection OK – the model answers.") else: tr("Error: ") & outcome.error

proc openAdvanced() =
  showAdvancedDialog(gDialog.hwnd, currentSettings(), gKeyShown, AdvancedActions(
    onApply: proc (updated: AiSettings) =
      gDraft.baseUrl = updated.baseUrl
      gDraft.reasoning = updated.reasoning
      gDraft.maxAgeHours = updated.maxAgeHours
      gDraft.maxBatch = updated.maxBatch
      gDraft.snippetChars = updated.snippetChars
      gProvider = providerIndexFor(gDraft.baseUrl)
      gDialog.requestFrames(),
    onShowKey: proc (plain: bool) =
      gKeyShown = plain
      gDialog.requestFrames(),
    onRerate: proc (ai: AiSettings): int =
      if gRerate.isNil: 0 else: gRerate(ai),
    onClearClicks: proc (): int =
      if gClearClicks.isNil: 0 else: gClearClicks(),
    getTopics: proc (): TopicHints =
      if gGetTopics.isNil: TopicHints() else: gGetTopics(),
    onResetTopics: proc () =
      if not gResetTopics.isNil: gResetTopics(),
    getOpacity: proc (): int =
      if gGetOpacity.isNil: DefaultWindowOpacity else: gGetOpacity(),
    onOpacity: proc (percent: int, save: bool) =
      if not gOnOpacity.isNil: gOnOpacity(percent, save),
    getTheme: proc (): int =
      if gGetTheme.isNil: 0 else: gGetTheme(),
    onTheme: proc (mode: int, save: bool) =
      if not gOnTheme.isNil: gOnTheme(mode, save),
    getLanguage: proc (): string =
      if gGetLanguage.isNil: AutoSetting else: gGetLanguage(),
    onLanguage: proc (code: string, save: bool) =
      if not gOnLanguage.isNil: gOnLanguage(code, save),
    getTuning: proc (): Tuning =
      if gGetTuning.isNil: Tuning() else: gGetTuning(),
    onTuning: proc (tuning: Tuning) =
      if not gOnTuning.isNil: gOnTuning(tuning)))

proc label(text: string, y: float32) =
  cursor(14, y + 5)
  imguilite.text(text)

proc feedDefs(): seq[FeedDef] =
  for row in gRows:
    result.add(FeedDef(url: fromBuffer(row.url), name: fromBuffer(row.name), category: row.category, enabled: row.enabled))

const FeedCheckTimeoutSec = 10

proc addableUrl(url: string): bool =
  ## Form and duplicate check (no network): a valid http(s) address that is not in the list yet.
  let before = cleanFeeds(feedDefs()).len
  var candidate = feedDefs()
  candidate.add(FeedDef(url: url, enabled: true))
  cleanFeeds(candidate).len > before

proc finishAddFeed(url: string) =
  ## Runs after the "Prüfe Feed …" frame is on screen: the request blocks (like the connection test of the AI tab).
  ## Only a feed that answers and parses is added, named after the feed's own title when it has one.
  let previousCursor = SetCursor(LoadCursorW(HINSTANCE(0), IDC_WAIT))
  let outcome = checkFeed(url, FeedCheckTimeoutSec, DefaultUserAgent, "")
  discard SetCursor(previousCursor)
  let problem = feedCheckMessage(outcome.status)
  if problem.len > 0:
    gStatus = ""
    showMessageDialog(gDialog.hwnd, tr("Feed not added"), problem, url)   # not just the status line: it must not be overlooked
    return
  let before = cleanFeeds(feedDefs()).len
  var candidate = feedDefs()
  candidate.add(FeedDef(url: url, name: outcome.title.splitWhitespace().join(" "), enabled: true))
  let cleaned = cleanFeeds(candidate)
  if cleaned.len <= before:   # not addable after all (e.g. a duplicate)
    gStatus = tr("Not a valid http(s) address – or the feed is already in the list.")
    return
  let added = cleaned[^1]
  gRows.insert(FeedRow(enabled: true, name: toBuffer(added.name, FeedFieldCapacity),
                       url: toBuffer(added.url, FeedFieldCapacity)), 0)   # on top: visible at once
  gNewUrl = toBuffer("", FeedFieldCapacity)
  gStatus = trf("Feed found (“{0}”) – applies with OK.", added.name)

proc addFeed(dialog: GlassDialog) =
  let url = fromBuffer(gNewUrl).strip()
  if url.len == 0: return
  if not addableUrl(url):
    gStatus = tr("Not a valid http(s) address – or the feed is already in the list.")
    return
  gStatus = tr("Checking feed …")
  dialog.runAfterFrame(proc () = finishAddFeed(url))   # show the status text before the request blocks

proc drawAiTab(dialog: GlassDialog) =
  if beginCard("##ai", 14, ContentY, ContentWidth, ContentHeight):
    label(tr("Provider"), 14)
    cursor(FieldX, 14); itemWidth(FieldWidth)
    if combo("##provider", providers(), gProvider) and gProvider == 0:
      gDraft.baseUrl = DefaultBaseUrl   # "OpenAI": the official endpoint; a custom URL is set in settings.json

    cursor(FieldX, 48); discard checkbox(tr("Enable AI rating"), gEnabled)

    label(tr("API key"), 80)
    cursor(FieldX, 80); itemWidth(FieldWidth); discard input("##key", gKey, password = not gKeyShown)
    cursor(FieldX, 108); help(tr("Leave empty to use the environment variable OPENAI_API_KEY"), FieldWidth)

    label(tr("Model"), 134)
    cursor(FieldX, 134); discard inputCombo("##model", gModel, Models, FieldWidth)

    label(tr("Interests"), 170)
    cursor(FieldX, 170); discard inputMultiline("##interests", gInterests, FieldWidth, 70)
    cursor(FieldX, 246); help(tr("e.g. energy transition, public transport. Matching stories are rated higher."), FieldWidth)

    label(tr("Minimum score"), 288)
    cursor(FieldX, 288); itemWidth(120); discard spin("##minscore", gMinScore, 0, 10)
    cursor(FieldX + 132, 293); help(tr("0 = show all"))

    label(tr("Options"), 324)
    cursor(FieldX, 324); discard checkbox(tr("Take my clicks into account"), gUseClicks)
    cursor(ContentWidth - 14 - 150, 320)
    if button(tr("Test connection"), 150, 32):
      if effectiveApiKey(AiSettings(apiKey: fromBuffer(gKey).strip())).len == 0:
        gStatus = tr("No API key given.")
      else:
        gStatus = tr("Testing …")
        dialog.runAfterFrame(runTest)   # the request blocks; show "Teste …" first
  endCard()

proc daemonChoice(): DaemonChoice =
  ## What the tab currently says. A section that is not shown cannot be on.
  DaemonChoice(useLocal: gUseLocal and gLocalFound, useRemote: gUseRemote, insecure: gInsecure,
               url: fromBuffer(gDaemonUrl).strip(), token: fromBuffer(gDaemonToken).strip())

proc probeLocal() =
  gLocalFound = not gDaemon.localFound.isNil and gDaemon.localFound()
  if not gLocalFound: gUseLocal = false

proc runDaemonTest() =
  let choice = daemonChoice()
  if choice.url.len == 0 or gDaemon.testRemote.isNil:
    gTestOk = false
    gTestResult = CrossIcon & " " & tr("Enter the address of the external FeedDaemon."); gStatus = ""; return
  let reason = gDaemon.testRemote(normalizeDaemonUrl(choice.url), choice.token, choice.insecure)
  gTestOk = reason.len == 0
  gTestResult = if gTestOk: CheckIcon & " " & tr("Connection ok.") else: CrossIcon & " " & trf("Connection failed: {0}", reason)
  gStatus = ""

proc drawDaemonTab(dialog: GlassDialog) =
  if beginCard("##daemon", 14, ContentY, ContentWidth, ContentHeight):
    cursor(14, 14)
    imguilite.text(if gLocalFound: tr("A local FeedDaemon was found.") else: tr("No local FeedDaemon found."))
    cursor(ContentWidth - 14 - 150, 8)
    if button(tr("Search again"), 150, 32): dialog.runAfterFrame(probeLocal)
    if gLocalFound:
      cursor(14, 52)
      if checkbox(tr("Use the local FeedDaemon"), gUseLocal) and gUseLocal: gUseRemote = false
      cursor(14, 80); help(tr("The daemon fetches the feeds for all programs; the board only reads the result."),
                           ContentWidth - 28)
    block remote:   # always offered, next to a local daemon too
      let top = if gLocalFound: 124'f32 else: 52'f32
      cursor(14, top)
      if checkbox(tr("Connect to an external FeedDaemon"), gUseRemote) and gUseRemote: gUseLocal = false
      label(tr("Address"), top + 36)
      cursor(FieldX, top + 36); itemWidth(FieldWidth); discard input("##daemonurl", gDaemonUrl)
      cursor(FieldX, top + 64); help(tr("e.g. http://server:8765 – over the internet use https or a VPN/SSH tunnel."), FieldWidth)
      label(tr("Token"), top + 96)
      cursor(FieldX, top + 96); itemWidth(FieldWidth - 48); discard input("##daemontoken", gDaemonToken, password = not gTokenShown)
      cursor(FieldX + FieldWidth - 40, top + 96)
      if button((if gTokenShown: HideIcon else: ShowIcon) & "##tokeneye", 40, 0): gTokenShown = not gTokenShown
      cursor(FieldX, top + 124); help(tr("Created on the server with: feeddaemon token create newsboard"), FieldWidth)
      cursor(FieldX, top + 150); discard checkbox(tr("Ignore certificate errors (self-signed https)"), gInsecure)
      cursor(ContentWidth - 14 - 150, top + 188)
      if button(tr("Test connection"), 150, 32):
        gTestResult = ""
        gStatus = tr("Testing …")
        dialog.runAfterFrame(runDaemonTest)
      if gTestResult.len > 0:
        cursor(14, top + 193); textStatus(gTestResult, gTestOk, ContentWidth - 14 - 150 - 14 - 14)
  endCard()

proc drawCategoriesTab() =
  let innerWidth = ContentWidth - 28
  if beginCard("##categories", 14, ContentY, ContentWidth, ContentHeight):
    cursor(14, 12); imguilite.text(tr("Preferred categories"))
    cursor(14, 34); help(tr("one per line · always first, +1 score · the AI fills the free tab places (at most 8)"), innerWidth)
    cursor(14, 54); discard inputMultiline("##preferred", gPreferred, innerWidth, 60)
    cursor(14, 124); imguilite.text(tr("Show less often"))
    cursor(14, 146); help(tr("one per line · the opposite: -1 score"), innerWidth)
    cursor(14, 166); discard inputMultiline("##avoided", gAvoided, innerWidth, 60)
    cursor(14, 236); imguilite.text(tr("Exclude"))
    cursor(14, 258); help(tr("one per line · category or keyword in the title (e.g. Sport, Football): hidden, not sent to the AI"),
                          innerWidth)
    cursor(14, 278); discard inputMultiline("##excluded", gExcluded, innerWidth, 60)
  endCard()

proc drawFeedsTab(dialog: GlassDialog) =
  const
    AddCardHeight = 74'f32
    ListHeight = ContentHeight - AddCardHeight - 8
    ScrollbarRoom = 18'f32
    NameWidth = 150'f32
    UrlX = 46 + NameWidth + 8
    DeleteWidth = 32'f32
  let urlWidth = ContentWidth - 12 - ScrollbarRoom - UrlX - DeleteWidth - 8
  if beginList("##feedlist", 14, ContentY, ContentWidth, ListHeight):
    var removeIndex = -1
    for index in 0 ..< gRows.len:
      let rowY = 6'f32 + index.float32 * 34
      cursor(8, rowY); discard checkbox("##on" & $index, gRows[index].enabled)
      cursor(46, rowY); itemWidth(NameWidth); discard input("##name" & $index, gRows[index].name)
      cursor(UrlX, rowY); itemWidth(urlWidth); discard input("##url" & $index, gRows[index].url)
      cursor(UrlX + urlWidth + 8, rowY)
      if button("x##del" & $index, DeleteWidth, 0): removeIndex = index
    if gRows.len == 0:
      cursor(10, 10); textMuted(tr("No feeds – at least one is needed."))
    if removeIndex >= 0: gRows.delete(removeIndex)   # after the loop: the rows were still being drawn
  endCard()
  if beginCard("##addfeed", 14, ContentY + ListHeight + 8, ContentWidth, AddCardHeight):
    cursor(14, 12); itemWidth(ContentWidth - 28 - 8 - 120); discard input("##newurl", gNewUrl)
    cursor(ContentWidth - 14 - 120, 12)
    if button(tr("Add"), 120, 0): addFeed(dialog)
    cursor(14, 44); help(tr("Address of an RSS/Atom feed, checked when added. Changes to the list apply with OK."), ContentWidth - 28)
  endCard()

proc drawContents(dialog: GlassDialog) =
  if beginTabBar("##tabs", 16, TabBarY):
    if beginTab("Feeds##feeds"):   # fixed ids: the selected tab survives a language switch
      drawFeedsTab(dialog); endTab()
    if beginTab(tr("AI & rating") & "##ai"):
      drawAiTab(dialog); endTab()
    if beginTab(tr("Categories") & "##categories"):
      drawCategoriesTab(); endTab()
    if beginTab(tr("FeedDaemon") & "##daemon"):
      drawDaemonTab(dialog); endTab()
    endTabBar()

  # -- status line and footer --------------------------------------------------------------------
  cursor(18, StatusY); help(gStatus, ClientWidth.float32 - 36)

  let footerY = ClientHeight.float32 - 14 - 32
  cursor(14, footerY)
  if button(tr("Advanced settings…"), 210, 32):
    dialog.runAfterFrame(openAdvanced)   # creating a window inside a frame would paint it re-entrantly
  cursor(ClientWidth.float32 - 14 - 90 - 8 - 84, footerY)
  if button("OK", 84, 32):
    let feeds = cleanFeeds(feedDefs())
    if feeds.len == 0:
      gStatus = tr("At least one valid feed is needed (tab “Feeds”).")
    else:
      if not gSave.isNil: gSave(currentSettings())
      if not gDaemon.onSave.isNil: gDaemon.onSave(daemonChoice())
      if feeds != gOriginalFeeds and not gSaveFeeds.isNil: gSaveFeeds(feeds)
      dialog.requestClose()
  sameLine()
  if button(tr("Cancel"), 90, 32): dialog.requestClose()
  cursor(14 + 210 + 8, footerY)
  if button("Debug", 80, 32) and not gGetDebug.isNil:
    showDebugDialog(gDialog.hwnd, gGetDebug())

proc openSettingsDialog(owner: HWND, ai: AiSettings, categories: seq[string],
                         onSave: proc (ai: AiSettings), onRerate: proc (ai: AiSettings): int,
                         onClearClicks: proc (): int, getTopics: proc (): TopicHints,
                         onResetTopics: proc (),
                         feeds: seq[FeedDef], onSaveFeeds: proc (feeds: seq[FeedDef]),
                         getDebug: proc (): string, getOpacity: proc (): int,
                         onOpacity: proc (percent: int, save: bool), getTheme: proc (): int,
                         onTheme: proc (mode: int, save: bool), getLanguage: proc (): string,
                         onLanguage: proc (code: string, save: bool),
                         getTuning: proc (): Tuning, onTuning: proc (tuning: Tuning), daemon: DaemonHooks) =
  if gOpen:
    discard SetForegroundWindow(gDialog.hwnd); return
  gOpen = true
  gSave = onSave
  gRerate = onRerate
  gClearClicks = onClearClicks
  gGetTopics = getTopics
  gResetTopics = onResetTopics
  gSaveFeeds = onSaveFeeds
  gGetDebug = getDebug
  gGetOpacity = getOpacity
  gOnOpacity = onOpacity
  gGetTheme = getTheme
  gOnTheme = onTheme
  gGetLanguage = getLanguage
  gOnLanguage = onLanguage
  gGetTuning = getTuning
  gOnTuning = onTuning
  gDaemon = daemon
  gUseLocal = daemon.initial.useLocal
  gUseRemote = daemon.initial.useRemote
  gInsecure = daemon.initial.insecure
  gDaemonUrl = toBuffer(daemon.initial.url, 512)
  gDaemonToken = toBuffer(daemon.initial.token, 512)
  gTokenShown = false
  gTestResult = ""
  probeLocal()
  gOriginalFeeds = feeds
  gRows = @[]
  for feed in feeds:
    gRows.add(FeedRow(enabled: feed.enabled, name: toBuffer(feed.name, FeedFieldCapacity),
                      url: toBuffer(feed.url, FeedFieldCapacity), category: feed.category))
  gNewUrl = toBuffer("", FeedFieldCapacity)
  gCategories = categories
  gDraft = ai
  gKeyShown = false
  gProvider = providerIndexFor(ai.baseUrl)
  gEnabled = ai.enabled
  gUseClicks = ai.useClicks
  gKey = toBuffer(ai.apiKey)
  gModel = toBuffer(ai.model)
  gInterests = toBuffer(ai.interests)
  gPreferred = toBuffer(ai.preferredCategories.join("\n"))
  gAvoided = toBuffer(ai.avoidedCategories.join("\n"))
  gExcluded = toBuffer(ai.excludedTerms.join("\n"))
  gMinScore = clamp(ai.minScore, 0, 10)
  gStatus = ""
  gDialog = openGlassDialog(owner, tr("Settings"), ClientWidth, ClientHeight, 40, false,
                            drawContents, onClosed = proc () = gOpen = false)

proc showSettingsDialog*(owner: HWND, services: SettingsServices) =
  openSettingsDialog(owner, services.ai, services.categories, services.onSave, services.onRerate,
                     services.onClearClicks, services.getTopics, services.onResetTopics,
                     services.feeds, services.onSaveFeeds, services.getDebug, services.getOpacity,
                     services.onOpacity, services.getTheme, services.onTheme, services.getLanguage,
                     services.onLanguage, services.getTuning, services.onTuning, services.daemon)
