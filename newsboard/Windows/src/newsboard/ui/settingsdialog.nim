## Settings window (opened by the gear icon), three tabs: the feed list, the AI options (provider, on/off, API key, model,
## interests, minimum score, clicks) and the reader's preferred categories. Rarely used options live in
## the "Erweiterte Einstellungen" window (advanceddialog.nim).
## The window works on a draft of the settings: the advanced window applies into it, and only OK here
## hands it to `onSave`; Cancel drops everything. Drawn in the glass style of the main window
## (glassdialog.nim).

import std/[strutils, json, tables]
import winim/lean
import winim/inc/commdlg   # GetOpenFileNameW / GetSaveFileNameW
import config, model, i18n
import ai/aiservice
from fetcher import DefaultUserAgent
import ui/dialogkit
import glassui/settingswindow
import ./advanceddialog, ./debugdialog, ./messagedialog, ./autostart

const
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]
  ClientWidth = 640'i32
  ClientHeight = 530'i32
  ContentWidth = ClientWidth.float32 - 28    # the frame (glassui/settingswindow) gives ContentY and the tab bar
  ContentHeight = 364'f32
  FieldX = 130'f32           # fields inside a card (card-local), labels at 14
  FieldWidth = ContentWidth - FieldX - 14
  CheckIcon = "\xEE\x9C\xBE"   # U+E73E (check mark)
  CrossIcon = "\xEE\x9C\x91"   # U+E711 (cancel cross)
  ShowIcon = "\xEE\x9E\xB3"   # Segoe MDL2 Assets U+E7B3 (eye): click to show the token
  HideIcon = "\xEE\xB4\x9A"   # U+ED1A (eye crossed out): click to hide it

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
  gKey, gModel, gInterests, gPreferred, gAvoided, gExcluded, gBaseUrl: string
  gMinScore: int
  gWindow: SettingsWindow    # the frame: tab bar, feed list, status line, OK / Cancel (glassui/settingswindow)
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
  gPairId, gPairUrl: string  # a running "Request access…" ("" = none) and the address it went to
  gPairInsecure: bool
  gPairNext: int64           # GetTickCount64 of the next poll
  gAutostart, gAutostartOriginal: bool   # the System tab: the Run-key entry (the registry is the truth)
  gGetNetwork: proc (): Network
  gOnNetwork: proc (network: Network)
  gUserAgent, gProxy: string             # the System tab's network card (fixed-size edit buffers)
  gFeedTimeout, gParallel: int

template gStatus(): var string = gWindow.status

proc mainValues(): MainValues =
  MainValues(enabled: gEnabled, useClicks: gUseClicks, apiKey: fromBuffer(gKey).strip(),
             model: fromBuffer(gModel).strip(), baseUrl: fromBuffer(gBaseUrl).strip(), interests: fromBuffer(gInterests).strip(), minScore: gMinScore,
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
      gBaseUrl = toBuffer(gDraft.baseUrl, 512)
      gProvider = providerIndexFor(gEnabled, gDraft.baseUrl)
      gDialog.requestFrames(),
    onShowKey: proc (plain: bool) =
      gKeyShown = plain
      gDialog.requestFrames(),
    onRerate: proc (aiSettings: AiSettings): int =
      if gRerate.isNil: 0 else: gRerate(aiSettings),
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

proc feedTexts(): FeedTexts =
  FeedTexts(noValidFeed: tr("No valid RSS/Atom feed at this address."),
            noConnection: tr("No connection – check the address or the network."),
            notFound: tr("Not found (404)."), serverAnswers: tr("The server answers with {0}."),
            couldNotCheck: tr("The feed could not be checked."), errorPrefix: tr("Error: "),
            notAdded: tr("Feed not added"),
            invalidOrDuplicate: tr("Not a valid http(s) address – or the feed is already in the list."),
            checking: tr("Checking feed …"), found: tr("Feed found (“{0}”) – applies with OK."),
            noFeeds: tr("No feeds – at least one is needed."), add: tr("Add"),
            addHelp: tr("Address of an RSS/Atom feed, checked when added. Changes to the list apply with OK."),
            minutesLabel: tr("Refresh every (min, 0 = default)"), weightLabel: tr("Weight"),
            importOpml: tr("Import OPML …"), exportOpml: tr("Export OPML …"),
            imported: tr("{0} feeds imported – apply with OK."), nothingImported: tr("No new feeds in this file."),
            exported: tr("{0} feeds exported."), fileFailed: tr("The file could not be read or written: "))

proc feedRows(feeds: seq[FeedDef]): seq[FeedRow] =
  for feed in feeds:
    result.add FeedRow(url: feed.url, name: feed.name, category: feed.category, enabled: feed.enabled,
                       refreshMinutes: feed.refreshMinutes, weight: feed.weight)

proc feedDefs(rows: seq[FeedRow]): seq[FeedDef] =
  for row in rows:
    result.add FeedDef(url: row.url, name: row.name, category: row.category, enabled: row.enabled,
                       refreshMinutes: row.refreshMinutes, weight: row.weight)

proc drawAiTab(dialog: GlassDialog) =
  if beginCard("##ai", 14, ContentY, ContentWidth, ContentHeight):
    label(tr("Provider"), 14)
    cursor(FieldX, 14); itemWidth(FieldWidth)
    if combo("##provider", providers(), gProvider):
      gEnabled = gProvider != 0
      if gProvider == 1: gBaseUrl = toBuffer(DefaultBaseUrl, 512)   # "OpenAI": the official endpoint

    if gProvider == 2:
      label(tr("URL"), 48)
      cursor(FieldX, 48); itemWidth(FieldWidth); discard input("##baseurl", gBaseUrl)

    beginDisabled(gProvider == 0)   # "No AI": key and model unused, kept for switching back
    label(tr("API key"), 80)
    cursor(FieldX, 80); itemWidth(FieldWidth); discard input("##key", gKey, password = not gKeyShown)
    cursor(FieldX, 108); help(tr("Leave empty to use the environment variable OPENAI_API_KEY"), FieldWidth)

    label(tr("Model"), 134)
    cursor(FieldX, 134); discard inputCombo("##model", gModel, Models, FieldWidth)
    endDisabled()

    label(tr("Interests"), 170)
    cursor(FieldX, 170); discard inputMultiline("##interests", gInterests, FieldWidth, 70)
    cursor(FieldX, 246); help(tr("e.g. energy transition, public transport. Matching stories are rated higher."), FieldWidth)

    label(tr("Minimum score"), 288)
    cursor(FieldX, 288); itemWidth(120); discard spin("##minscore", gMinScore, 0, 10)
    cursor(FieldX + 132, 293); help(tr("0 = show all"))

    label(tr("Options"), 324)
    cursor(FieldX, 324); discard checkbox(tr("Take my clicks into account"), gUseClicks)
    cursor(ContentWidth - 14 - 150, 320)
    beginDisabled(gProvider == 0)   # nothing to test without a provider
    if button(tr("Test connection"), 150, 32):
      if effectiveApiKey(AiSettings(apiKey: fromBuffer(gKey).strip())).len == 0:
        gStatus = tr("No API key given.")
      else:
        gStatus = tr("Testing …")
        dialog.runAfterFrame(runTest)   # the request blocks; show "Teste …" first
    endDisabled()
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

proc startPairing() =
  ## "Request access…": the daemon answers a code; the user allows it on the server, pollPairing collects the token.
  let choice = daemonChoice()
  gStatus = ""
  gTestOk = false
  if choice.url.len == 0 or gDaemon.requestAccess.isNil:
    gTestResult = CrossIcon & " " & tr("Enter the address of the external FeedDaemon."); return
  let url = normalizeDaemonUrl(choice.url)
  let started = gDaemon.requestAccess(url, choice.insecure)
  if started.error.len > 0:
    gTestResult = CrossIcon & " " & trf("Connection failed: {0}", started.error); return
  (gPairId, gPairUrl, gPairInsecure) = (started.requestId, url, choice.insecure)
  gPairNext = GetTickCount64() + 2000
  gDialog.ticking = true   # redraw without input so the poll below runs
  gTestOk = true
  gTestResult = trf("Code {0}: allow this request on the server (feeddaemonctl). Waiting …", started.code)

proc pollPairing() =
  # shortcut: polls on the UI thread like "Test connection" (fast on a LAN), a stalled server freezes the window for the HTTP timeout
  if gPairId.len == 0: return
  let check = gDaemon.checkAccess(gPairUrl, gPairInsecure, gPairId)
  gPairNext = GetTickCount64() + 2000
  if check.state in ["pending", "error"]: return
  gPairId = ""
  gDialog.ticking = false
  gTestOk = check.state == "approved"
  case check.state
  of "approved":
    gDaemonToken = toBuffer(check.token, 512)
    gUseRemote = true
    gUseLocal = false
    gTestResult = CheckIcon & " " & tr("Access granted. Click OK to save.")
  of "denied": gTestResult = CrossIcon & " " & tr("The request was denied on the server.")
  else: gTestResult = CrossIcon & " " & tr("The request expired. Ask again.")

proc drawDaemonTab(dialog: GlassDialog) =
  if gPairId.len > 0 and GetTickCount64() >= gPairNext:
    gPairNext = GetTickCount64() + 60_000   # not again before this poll has run
    dialog.runAfterFrame(pollPairing)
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
      cursor(FieldX, top + 122)
      beginDisabled(gPairId.len > 0)
      if button(tr("Request access…"), 170, 26):
        gTestResult = ""
        gStatus = tr("Testing …")
        dialog.runAfterFrame(startPairing)
      endDisabled()
      cursor(FieldX + 180, top + 126); help(tr("or: feeddaemon token create newsboard"), FieldWidth - 180)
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

proc pickFile(save: bool): string =
  ## Export (save) / import (open) file picker for *.json; "" when cancelled.
  var pathBuf: array[520, WCHAR]   # in: suggested file name, out: the chosen path
  if save:
    let name = newWideCString("newsboard-config.json")
    copyMem(addr pathBuf[0], unsafeAddr name[0], (name.len + 1) * 2)
  var openFileName: OPENFILENAMEW
  openFileName.lStructSize = DWORD(sizeof(OPENFILENAMEW))
  openFileName.hwndOwner = gDialog.hwnd
  # newWideCString stops at the first NUL, so build the double-NUL filter by hand
  var filterBuf: seq[WCHAR]
  for part in ["JSON files (*.json)", "*.json", "All files (*.*)", "*.*"]:
    let wide = newWideCString(part)
    for idx in 0 ..< wide.len: filterBuf.add(WCHAR(wide[idx]))
    filterBuf.add(WCHAR(0))
  filterBuf.add(WCHAR(0))
  openFileName.lpstrFilter = cast[LPCWSTR](addr filterBuf[0])
  openFileName.lpstrFile = cast[LPWSTR](addr pathBuf[0])
  openFileName.nMaxFile = 520
  openFileName.lpstrDefExt = "json"
  openFileName.Flags = DWORD(if save: OFN_OVERWRITEPROMPT or OFN_PATHMUSTEXIST
                             else: OFN_FILEMUSTEXIST or OFN_PATHMUSTEXIST)
  let ok = if save: GetSaveFileNameW(addr openFileName) else: GetOpenFileNameW(addr openFileName)
  if ok != 0: result = $cast[WideCString](addr pathBuf[0])

proc exportConfig() =
  let path = pickFile(true)
  if path.len == 0: return
  try:
    var settings = loadSettings()   # the saved state; the AI part is what this window currently shows
    settings.ai = currentSettings()
    saveSettings(settings, path)
    gStatus = tr("Config exported.")
  except CatchableError as e:
    gStatus = tr("Could not write the file: ") & e.msg

proc importConfig() =
  ## The AI and FeedDaemon values of the file land in the fields; they apply with OK.
  let path = pickFile(false)
  if path.len == 0: return
  try:
    if parseJson(readFile(path)).kind != JObject: raise newException(ValueError, "")
  except CatchableError:
    gStatus = tr("This is not a Newsboard config file."); return
  let imported = loadSettings(path)
  gDraft = imported.ai
  gEnabled = gDraft.enabled
  gProvider = providerIndexFor(gEnabled, gDraft.baseUrl)
  gBaseUrl = toBuffer(gDraft.baseUrl, 512)
  gUseClicks = gDraft.useClicks
  gKey = toBuffer(gDraft.apiKey)
  gModel = toBuffer(gDraft.model)
  gInterests = toBuffer(gDraft.interests)
  gPreferred = toBuffer(gDraft.preferredCategories.join("\n"))
  gAvoided = toBuffer(gDraft.avoidedCategories.join("\n"))
  gExcluded = toBuffer(gDraft.excludedTerms.join("\n"))
  gMinScore = clamp(gDraft.minScore, 0, 10)
  gUseLocal = imported.useDaemon and not imported.daemonRemote and gLocalFound
  gUseRemote = imported.daemonRemote
  gInsecure = imported.daemonInsecure
  gDaemonUrl = toBuffer(imported.daemonUrl, 512)
  gDaemonToken = toBuffer(imported.daemonToken, 512)
  gStatus = tr("Imported – applies with OK (Cancel discards it).")

proc drawSystemTab(dialog: GlassDialog) =
  if beginCard("##system", 14, ContentY, ContentWidth, 176):
    cursor(14, 14); discard checkbox(tr("Start with Windows"), gAutostart)
    cursor(14, 52)
    if button(tr("Export config…"), 170, 32): dialog.runAfterFrame(exportConfig)
    sameLine()
    if button(tr("Import config…"), 170, 32): dialog.runAfterFrame(importConfig)
    cursor(14, 88); help(tr("Export writes the AI and FeedDaemon settings (keys stay encrypted for this Windows user)."),
                         ContentWidth - 28)
    cursor(14, 130)
    if button("Debug", 80, 32) and not gGetDebug.isNil: showDebugDialog(gDialog.hwnd, gGetDebug())
  endCard()
  if not gOnNetwork.isNil and beginCard("##network", 14, ContentY + 184, ContentWidth, 180):
    cursor(14, 12); textMuted(tr("Network & fetching"))
    label(tr("User agent"), 38)
    cursor(FieldX, 38); itemWidth(FieldWidth); discard input("##useragent", gUserAgent)
    label(tr("HTTP proxy"), 70)
    cursor(FieldX, 70); itemWidth(FieldWidth); discard input("##proxy", gProxy)
    cursor(FieldX, 98); help(tr("host:port, empty = Windows setting"), FieldWidth)
    label(tr("Parallel requests"), 118)
    cursor(FieldX, 118); itemWidth(110); discard spin("##parallel", gParallel, 1, 16)
    label(tr("Feed timeout (sec)"), 146)
    cursor(FieldX, 146); itemWidth(110); discard spin("##timeout", gFeedTimeout, 3, 120)
    cursor(FieldX + 122, 151); help(tr("applies from the next refresh"))
  endCard()

proc okPressed(feeds: seq[FeedRow], feedsChanged: bool): string =
  if gAutostart != gAutostartOriginal: setAutostart(gAutostart)
  if not gOnNetwork.isNil:
    gOnNetwork(Network(feedTimeoutSec: gFeedTimeout, parallelRequests: gParallel,
                       userAgent: fromBuffer(gUserAgent), proxy: fromBuffer(gProxy)))
  if not gSave.isNil: gSave(currentSettings())
  if not gDaemon.onSave.isNil: gDaemon.onSave(daemonChoice())
  if feedsChanged and not gSaveFeeds.isNil: gSaveFeeds(feedDefs(feeds))
  ""

proc footerButtons(dialog: GlassDialog, y: float32) =
  cursor(14, y)
  if button(tr("Advanced settings…"), 210, 32):
    dialog.runAfterFrame(openAdvanced)   # creating a window inside a frame would paint it re-entrantly

var gFeedIntervals: Table[string, int]   # set by showSettingsDialog before the window opens

proc openSettingsDialog(owner: HWND, aiSettings: AiSettings, categories: seq[string],
                         onSave: proc (aiSettings: AiSettings), onRerate: proc (aiSettings: AiSettings): int,
                         onClearClicks: proc (): int, getTopics: proc (): TopicHints,
                         onResetTopics: proc (),
                         feeds: seq[FeedDef], onSaveFeeds: proc (feeds: seq[FeedDef]),
                         getDebug: proc (): string, getOpacity: proc (): int,
                         onOpacity: proc (percent: int, save: bool), getTheme: proc (): int,
                         onTheme: proc (mode: int, save: bool), getLanguage: proc (): string,
                         onLanguage: proc (code: string, save: bool),
                         getTuning: proc (): Tuning, onTuning: proc (tuning: Tuning),
                         getNetwork: proc (): Network, onNetwork: proc (network: Network), daemon: DaemonHooks) =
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
  gGetNetwork = getNetwork
  gOnNetwork = onNetwork
  if not getNetwork.isNil:
    let network = getNetwork()
    gUserAgent = toBuffer(network.userAgent)
    gProxy = toBuffer(network.proxy)
    gFeedTimeout = network.feedTimeoutSec
    gParallel = network.parallelRequests
  gDaemon = daemon
  gUseLocal = daemon.initial.useLocal
  gUseRemote = daemon.initial.useRemote
  gInsecure = daemon.initial.insecure
  gDaemonUrl = toBuffer(daemon.initial.url, 512)
  gDaemonToken = toBuffer(daemon.initial.token, 512)
  gTokenShown = false
  gTestResult = ""
  gPairId = ""
  gAutostart = isAutostart()
  gAutostartOriginal = gAutostart
  probeLocal()
  gCategories = categories
  gDraft = aiSettings
  gKeyShown = false
  gEnabled = aiSettings.enabled
  gProvider = providerIndexFor(gEnabled, aiSettings.baseUrl)
  gBaseUrl = toBuffer(aiSettings.baseUrl, 512)
  gUseClicks = aiSettings.useClicks
  gKey = toBuffer(aiSettings.apiKey)
  gModel = toBuffer(aiSettings.model)
  gInterests = toBuffer(aiSettings.interests)
  gPreferred = toBuffer(aiSettings.preferredCategories.join("\n"))
  gAvoided = toBuffer(aiSettings.avoidedCategories.join("\n"))
  gExcluded = toBuffer(aiSettings.excludedTerms.join("\n"))
  gMinScore = clamp(aiSettings.minScore, 0, 10)
  var spec = initSettingsSpec(tr("Settings"), ClientWidth, ClientHeight)
  spec.feedsTitle = tr("Feeds")
  spec.feeds = feedRows(feeds)
  spec.feedTexts = feedTexts()
  spec.feedOptions = true
  spec.feedIntervals = gFeedIntervals
  spec.userAgent = DefaultUserAgent
  spec.feedsProblem = proc (title, message, url: string) = showMessageDialog(gDialog.hwnd, title, message, url)
  spec.noFeedsMessage = tr("At least one valid feed is needed (tab “Feeds”).")
  spec.okText = "OK"
  spec.cancelText = tr("Cancel")
  spec.tabs = @[
    SettingsTab(id: "ai", title: tr("AI & rating"), draw: drawAiTab),
    SettingsTab(id: "categories", title: tr("Categories"), draw: proc (dialog: GlassDialog) = drawCategoriesTab()),
    SettingsTab(id: "daemon", title: tr("FeedDaemon"), draw: drawDaemonTab),
    SettingsTab(id: "system", title: tr("System"), draw: drawSystemTab)]
  spec.footerLeft = footerButtons
  spec.onOk = okPressed
  spec.blocksOwner = false
  spec.onClosed = proc (accepted: bool) = gOpen = false
  gWindow = openSettingsWindow(owner, spec)
  gDialog = gWindow.dialog

proc showSettingsDialog*(owner: HWND, services: SettingsServices) =
  gFeedIntervals = services.feedIntervals
  openSettingsDialog(owner, services.ai, services.categories, services.onSave, services.onRerate,
                     services.onClearClicks, services.getTopics, services.onResetTopics,
                     services.feeds, services.onSaveFeeds, services.getDebug, services.getOpacity,
                     services.onOpacity, services.getTheme, services.onTheme, services.getLanguage,
                     services.onLanguage, services.getTuning, services.onTuning,
                     services.getNetwork, services.onNetwork, services.daemon)
