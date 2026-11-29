## The settings window (opened by the gear button): a glass dialog (glassui, Dear ImGui over a DX11 swapchain) with the
## tabs Feed, AI and About, in the style of Newsboard's settings. The Feed tab is the feed list editor shared by all
## programs (glassui/feededitor). `showSettings` returns at once; OK / Cancel / closing the window call `done`.
import std/[strutils, atomics]
import winim/lean
import glassui/[settingswindow, palette]
import entitymesh/[config, aitest, platform]

const
  ClientWidth = 640'i32
  ClientHeight = 530'i32
  ContentWidth = ClientWidth.float32 - 28    # the frame (glassui/settingswindow) gives ContentY, tab bar, footer
  ContentHeight = 364'f32
  FieldX = 130'f32             # fields inside a card (card-local), labels at 14
  FieldWidth = ContentWidth - FieldX - 14
  ShowIcon = "\xEE\x9E\xB3"    # Segoe MDL2 Assets U+E7B3 (eye): click to show the key
  HideIcon = "\xEE\xB4\x9A"    # U+ED1A (eye crossed out)
  UserAgent = "EntityMesh/0.1"
  ProviderLabels = ["Anthropic (Claude)", "OpenAI-compatible", "Google Gemini", "Mistral"]
  aboutVersion = block:
    var v = "?"
    for l in staticRead("../../entitymesh.nimble").splitLines:
      if l.startsWith("version"): v = l.split('"')[1]
    v

type Done = proc (ok: bool, cfg: AiCfg, feeds: seq[FeedCfg]) {.nimcall.}

var
  gWindow: SettingsWindow      # the frame: tab bar, feed list, status line, OK / Cancel
  gOpen: bool
  gDone: Done
  gCur: AiCfg                  # what the window was opened with (handed back on Cancel)
  gCurFeeds: seq[FeedCfg]
  gResult: tuple[ok: bool, cfg: AiCfg, feeds: seq[FeedCfg]]
  gProvider: int
  gEnabled: bool
  gEndpoint, gModel, gKey: string        # fixed-size edit buffers (imguilite.toBuffer)
  gKeyShown: bool
  gModels: seq[string]                   # the model list of the provider (from the last successful test)
  gTestThread: Thread[AiCfg]
  gTestState: Atomic[int]                # 0 idle, 1 running, 2 finished (result in gTestMsg / gTestModels)
  gTestMsg: string                       # written by the test thread before it sets gTestState to 2
  gTestModels: seq[string]
  gTestProvider: string
  gTestResult: string                    # the verdict shown next to the button ("" = none yet)
  gTestOk: bool

proc providerName(): string = AiProviders[clamp(gProvider, 0, AiProviders.high)]

proc currentCfg(): AiCfg =
  AiCfg(enabled: gEnabled, provider: providerName(), endpoint: fromBuffer(gEndpoint).strip(),
        model: fromBuffer(gModel).strip(), apiKey: fromBuffer(gKey).strip())

proc rowsOf(feeds: seq[FeedCfg]): seq[FeedRow] =
  for feed in feeds: result.add FeedRow(url: feed.url, name: feed.name, enabled: feed.enabled)

proc feedsOf(rows: seq[FeedRow]): seq[FeedCfg] =
  for row in rows: result.add FeedCfg(url: row.url, name: row.name, enabled: row.enabled)

proc testMain(config: AiCfg) {.thread.} =
  {.cast(gcsafe).}:
    (gTestMsg, gTestModels) = testConnection(config)
    gTestState.store(2)

proc startTest() =
  if gTestState.load() != 0: return
  gTestResult = ""
  gTestProvider = providerName()
  gTestState.store(1)
  createThread(gTestThread, testMain, currentCfg())

proc collectTest() =
  ## Draw thread: takes over the verdict of a finished test.
  joinThread(gTestThread)
  gTestResult = gTestMsg
  gTestOk = gTestMsg.startsWith("OK")
  if gTestModels.len > 0:
    saveAiModels(gTestProvider, gTestModels)          # remembered for the next time the window opens
    if providerName() == gTestProvider: gModels = gTestModels
  gTestState.store(0)

proc providerChanged() =
  ## A provider switch swaps the endpoint only while it still holds a provider's default; the model of the other provider
  ## is of no use.
  let provider = providerName()
  let endpoint = fromBuffer(gEndpoint).strip()
  var epDefault = endpoint.len == 0
  for providerKind in AiProviders:
    if endpoint == aiDefaultEndpoint(providerKind): epDefault = true
  if epDefault: gEndpoint = toBuffer(aiDefaultEndpoint(provider), 512)
  gModels = loadAiModels(provider)
  gModel = toBuffer("", 512)
  gTestResult = ""

proc label(text: string, y: float32) =
  cursor(14, y + 5)
  imguilite.text(text)

proc drawAiTab(dialog: GlassDialog) =
  if gTestState.load() == 2: collectTest()
  if beginCard("##ai", 14, ContentY, ContentWidth, ContentHeight):
    label("Provider", 14)
    cursor(FieldX, 14); itemWidth(FieldWidth)
    var chosen = gProvider
    if combo("##provider", ProviderLabels, chosen) and chosen != gProvider:
      gProvider = chosen
      providerChanged()

    label("Endpoint", 52)
    cursor(FieldX, 52); itemWidth(FieldWidth); discard input("##endpoint", gEndpoint)

    label("Model", 90)
    cursor(FieldX, 90)
    if gModels.len > 0: discard inputCombo("##model", gModel, gModels, FieldWidth - 104)
    else:
      itemWidth(FieldWidth - 104); discard input("##model", gModel)
    cursor(FieldX + FieldWidth - 96, 90)
    if button("Prices", 96, 0): openUrl(aiPricingUrl(providerName()))

    label("API key", 128)
    cursor(FieldX, 128); itemWidth(FieldWidth - 48); discard input("##key", gKey, password = not gKeyShown)
    cursor(FieldX + FieldWidth - 40, 128)
    if button((if gKeyShown: HideIcon else: ShowIcon) & "##keyeye", 40, 0): gKeyShown = not gKeyShown
    cursor(FieldX, 158); help("Stored encrypted for this Windows user (DPAPI) in settings.json.", FieldWidth)

    cursor(FieldX, 196); discard checkbox("Use AI to rate entities", gEnabled)

    cursor(ContentWidth - 14 - 150, 240)
    if gTestState.load() == 1:
      discard button("Testing …##test", 150, 32)
      requestFrames(gWindow.dialog, 1)
    elif button("Test connection##test", 150, 32):
      startTest()
    if gTestResult.len > 0:
      cursor(14, 245); textStatus(gTestResult, gTestOk, ContentWidth - 14 - 150 - 14 - 14)
  endCard()

proc drawThemeTab(dialog: GlassDialog) =
  discard dialog
  if beginCard("##theme", 14, ContentY, ContentWidth, ContentHeight):
    cursor(14, 16); imguilite.text("Theme")
    cursor(14, 52)
    var mode = if gGetTheme != nil: gGetTheme() else: 0
    var changed = radio("Automatic (follow Windows)", mode, 0)
    cursor(14, 84); changed = radio("Light", mode, 1) or changed
    cursor(14, 116); changed = radio("Dark", mode, 2) or changed
    if changed and gSetTheme != nil: gSetTheme(mode)
    cursor(14, 170)
    textWrapped("The main window changes at once. This window takes the new colours the next time it is opened. The key T in the main window cycles the choice too.",
                ContentWidth - 28)
  endCard()

proc drawAboutTab(dialog: GlassDialog) =
  discard dialog
  if beginCard("##about", 14, ContentY, ContentWidth, ContentHeight):
    cursor(14, 16); imguilite.text("EntityMesh")
    cursor(14, 42); textMuted("Version " & aboutVersion)
    cursor(14, 80)
    textWrapped("A knowledge-graph viewer for the entities in your news feeds: who and what appears together, and how strongly.",
                ContentWidth - 28)
    cursor(14, 150); imguilite.text("Data folder")
    cursor(14, 174); textWrapped(dataDir(), ContentWidth - 28)
    cursor(14, 222)
    if button("Open data folder", 170, 32): openUrl(dataDir())
  endCard()

proc okPressed(feeds: seq[FeedRow], feedsChanged: bool): string =
  discard feedsChanged
  var cfg = currentCfg()
  if cfg.endpoint.len == 0: cfg.endpoint = aiDefaultEndpoint(cfg.provider)
  gResult = (true, cfg, feedsOf(feeds))
  ""

proc closed() =
  if gTestState.load() != 0:
    joinThread(gTestThread)                      # a test still in flight (at most its 10 s timeout)
    gTestState.store(0)
  gOpen = false
  let done = gDone
  gDone = nil
  if done != nil:
    if gResult.ok: done(true, gResult.cfg, gResult.feeds)
    else: done(false, gCur, gCurFeeds)

proc themePalette(): GlassPalette =
  ## The dialog follows the theme chosen in the main window (not only the system's).
  let dark = if gIsDark != nil: gIsDark() else: systemUsesDark()
  if dark:
    GlassPalette(bg: 0x14181E, text: 0xECEDEF, muted: 0x9298A2, accent: 0x5B9BFF, hot: 0xFFA552, dark: true, tintAlpha: 0.74)
  else:
    GlassPalette(bg: 0xF3F5F9, text: 0x1E2025, muted: 0x636872, accent: 0x2F6FDE, hot: 0xD9480F, dark: false, tintAlpha: 0.72)

proc showSettings*(cur: AiCfg, feeds: seq[FeedCfg], done: Done) =
  ## Non-blocking (modal for the main window). `done(true, cfg, feeds)` after OK, `done(false, cur, feeds)` otherwise.
  if gOpen:
    discard SetForegroundWindow(gWindow.dialog.hwnd)
    return
  gOpen = true
  setPaletteProvider(themePalette)
  gDone = done
  gCur = cur
  gCurFeeds = feeds
  gResult = (false, cur, feeds)
  gProvider = max(0, AiProviders.find(cur.provider))
  gEnabled = cur.enabled
  gEndpoint = toBuffer(cur.endpoint, 512)
  gModel = toBuffer(cur.model, 512)
  gKey = toBuffer(cur.apiKey, 512)
  gKeyShown = false
  gModels = loadAiModels(cur.provider)
  gTestResult = ""
  gTestState.store(0)
  let settings = loadSettings()
  var spec = initSettingsSpec("Settings", ClientWidth, ClientHeight)
  spec.blocksOwner = true
  spec.feeds = rowsOf(feeds)
  spec.userAgent = UserAgent
  spec.noFeedsMessage = "At least one valid feed is needed (tab “Feeds”)."
  spec.tabs = @[SettingsTab(id: "ai", title: "AI", draw: drawAiTab),
                SettingsTab(id: "theme", title: "Theme", draw: drawThemeTab),
                SettingsTab(id: "about", title: "About", draw: drawAboutTab)]
  spec.idleStatus = (if settings.useDaemon: "Fetching: feed daemon when running, else built-in" else: "Fetching: built-in only") &
                    " · every " & $settings.refreshMinutes & " min · articles up to " & $settings.maxAgeDays & " days old"
  spec.onOk = okPressed
  spec.onClosed = proc (accepted: bool) = closed()
  gWindow = openSettingsWindow(gHwnd, spec)
