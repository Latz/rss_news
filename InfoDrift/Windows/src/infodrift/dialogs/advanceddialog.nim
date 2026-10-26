## "Advanced" settings, opened from the settings dialog's Advanced... button: custom colours, feeds & network,
## performance and system options on four tabs. Drawn in the glass style (glassui, Dear ImGui) like Newsboard's
## advanced window. Works on a copy of the Config; OK hands the copy back through `onDone`, the settings dialog
## saves it with its own OK/Apply. The values' rules live in advancedlogic.nim.

import std/strutils
import winim/lean
import winim/inc/commdlg
import ../config
import ../theme
import ../autostart
import ../../glassui/[glassdialog, imguilite]
import ./[wincontrols, advancedlogic]

const
  DLG_TITLE     = "Advanced settings"
  ClientWidth   = 540'i32
  ClientHeight  = 482'i32
  TabBarY       = 50'f32
  ContentY      = 88'f32          # the card under the tab bar
  CardX         = 14'f32
  CardWidth     = 512'f32
  FieldX        = 190'f32         # fields inside a card (card-local), labels at 14
  FieldWidth    = CardWidth - FieldX - 14
  StatusY       = ContentY + 318'f32   # below the tallest tab (system, with the network card)
  TextCapacity  = 256

  # ChooseColor flags (commdlg)
  CC_RGBINIT    = 0x00000001'i32   # start with the colour in rgbResult
  CC_FULLOPEN   = 0x00000002'i32   # show the custom-colour section right away
  CC_ENABLEHOOK = 0x00000010'i32   # use lpfnHook (dark-mode hook)

type AdvancedDone* = proc (accepted: bool, cfg: Config)

var
  gOpen: bool
  gWork: Config            # working copy, handed back only on OK
  gOnDone: AdvancedDone
  gAccepted: bool
  gUserAgent, gProxy: string   # fixed-size edit buffers
  gHighlight, gExclude: string # the two keyword lists as text (one per line or comma-separated)
  gStatus: string
  gCustColors: array[16, COLORREF]   # the colour dialog's "custom colours" slots (kept between openings)
  pickFile*: proc(save: bool): string {.nimcall.}   # test seam: replaces the common file dialog

proc colorRef(rgb: int): COLORREF = COLORREF(swapRb(rgb))   # 0xRRGGBB -> COLORREF (0x00BBGGRR)

proc pickColor(hwnd: HWND, current: int): int =
  ## Native colour dialog; returns `current` when cancelled.
  var chooseColor: TCHOOSECOLORW
  chooseColor.lStructSize  = DWORD(sizeof(TCHOOSECOLORW))
  chooseColor.hwndOwner    = hwnd
  chooseColor.rgbResult    = colorRef(current)
  chooseColor.lpCustColors = addr gCustColors[0]
  chooseColor.Flags        = DWORD(CC_RGBINIT or CC_FULLOPEN or CC_ENABLEHOOK)
  chooseColor.lpfnHook     = darkDialogHook
  if ChooseColorW(addr chooseColor) != 0: swapRb(chooseColor.rgbResult.int) else: current

proc fileDialog(hwnd: HWND, save: bool): string =
  ## Export (save) / import (open) file picker for *.json; "" when cancelled.
  if not pickFile.isNil: return pickFile(save)
  pickFileDialog(hwnd, save, "JSON files (*.json)", "*.json", "infodrift-config.json", "json")

proc collect(): Config =
  ## The edited values, clamped.
  result = gWork
  result.userAgent = fromBuffer(gUserAgent).strip()
  result.proxyServer = fromBuffer(gProxy).strip()
  result.highlightKeywords = parseKeywords(fromBuffer(gHighlight))
  result.globalFilters = parseKeywords(fromBuffer(gExclude))
  clampAdvanced(result)

proc label(text: string, y: float32) =
  cursor(14, y + 5)
  imguilite.text(text)

proc colorRow(dialog: GlassDialog, name: string, y: float32, current: int, onPicked: proc (picked: int)) =
  ## A colour swatch with a button that opens the native colour dialog (after the frame: it blocks).
  label(name, y)
  cursor(FieldX, y); var open = colorButton("##swatch" & name, current, 56, 24)
  cursor(FieldX + 68, y - 1); open = button("Change...##" & name, 110, 26) or open
  if open:
    dialog.runAfterFrame(proc () =
      let picked = pickColor(dialog.hwnd, current)
      if picked != current: onPicked(picked))

proc drawAppearanceTab(dialog: GlassDialog) =
  if beginCard("##colors", CardX, ContentY, CardWidth, 224):
    cursor(14, 12); textMuted("Custom colours")
    colorRow(dialog, "Background", 40, gWork.customBg,
             proc (color: int) = gWork.customBg = color; gWork.themeKind = tkCustom)
    colorRow(dialog, "Text", 72, gWork.customText,
             proc (color: int) = gWork.customText = color; gWork.themeKind = tkCustom)
    colorRow(dialog, "Accent / hover", 104, gWork.customAccent,
             proc (color: int) = gWork.customAccent = color; gWork.themeKind = tkCustom)
    colorRow(dialog, "Highlight", 136, gWork.customHighlight,
             proc (color: int) = gWork.customHighlight = color)   # applies in every theme: no switch to Custom
    cursor(14, 176)
    help(if gWork.themeKind == tkCustom: "Used by Theme: Custom."
         else: "Changing background/text/accent switches Theme to Custom.", CardWidth - 28)
  endCard()

proc drawKeywordsTab() =
  if beginCard("##highlight", CardX, ContentY, CardWidth, 118):
    cursor(14, 12); textMuted("Highlight keywords (one per line or comma-separated)")
    cursor(14, 38); discard inputMultiline("##highlighttext", gHighlight, 484, 64)
  endCard()
  if beginCard("##exclude", CardX, ContentY + 126, CardWidth, 118):
    cursor(14, 12); textMuted("Exclude keywords: matching headlines are hidden")
    cursor(14, 38); discard inputMultiline("##excludetext", gExclude, 484, 64)
  endCard()
  if beginCard("##keywords", CardX, ContentY + 252, CardWidth, 64):
    cursor(14, 12); textMuted("Keyword matching")
    cursor(14, 34); discard checkbox("Match whole words only", gWork.wholeWordKeywords)
  endCard()

proc drawNetworkCard(y: float32) =
  ## Under the System tab, below the system card.
  if beginCard("##network", CardX, y, CardWidth, 176):
    cursor(14, 12); textMuted("Network & fetching")
    label("User agent", 38)
    cursor(FieldX, 38); itemWidth(FieldWidth); discard input("##useragent", gUserAgent)
    label("HTTP proxy (host:port)", 70)
    cursor(FieldX, 70); itemWidth(FieldWidth); discard input("##proxy", gProxy)
    label("Parallel requests", 102)
    cursor(FieldX, 102); itemWidth(110); discard spin("##parallel", gWork.parallelRequests, 1, 16)
    cursor(FieldX + 122, 107); help("one host at a time")
    label("Feed timeout (sec)", 134)
    cursor(FieldX, 134); itemWidth(110); discard spin("##timeout", gWork.feedTimeoutSec, 1, 600)
  endCard()

proc drawPerformanceTab() =
  if beginCard("##performance", CardX, ContentY, CardWidth, 216):
    cursor(14, 12); textMuted("Performance & rendering")
    label("Max frame rate (FPS)", 38)
    cursor(FieldX, 38); itemWidth(110); discard spin("##fps", gWork.maxFps, 0, 240)
    cursor(FieldX + 122, 43); help("0 = display rate")
    cursor(14, 72); discard checkbox("Pause on hover", gWork.pauseOnHover)
    cursor(14, 100); discard checkbox("Pause in fullscreen", gWork.pauseOnFullscreen)
    cursor(14, 136); textMuted("Keyword alerts")
    label("Hold highlighted headline (sec)", 162)
    cursor(FieldX + 90, 162); itemWidth(110); discard spin("##hold", gWork.alertHoldSecs, 0, 60)
    cursor(14, 190); discard checkbox("Glow around the ticker", gWork.alertGlow)
  endCard()

proc drawSystemTab(dialog: GlassDialog) =
  if beginCard("##system", CardX, ContentY, CardWidth, 124):
    cursor(14, 12); textMuted("System & integration")
    cursor(14, 38); discard checkbox("Start with Windows", gWork.autostart)
    cursor(14, 74)
    if button("Export config...", 170, 32):
      dialog.runAfterFrame(proc () =
        let path = fileDialog(dialog.hwnd, true)
        if path.len == 0: return
        try:
          saveConfig(collect(), path)
          gStatus = "Config exported."
        except CatchableError as e:
          gStatus = "Could not write the file: " & e.msg)
    sameLine()
    if button("Import config...", 170, 32):
      dialog.runAfterFrame(proc () =
        let path = fileDialog(dialog.hwnd, false)
        if path.len == 0: return
        if not isConfigFile(path):
          gStatus = "This is not a InfoDrift config file."
          return
        gWork = importKeepingGeometry(collect(), loadConfig(path))
        gUserAgent = toBuffer(gWork.userAgent, TextCapacity)
        gProxy = toBuffer(gWork.proxyServer, TextCapacity)
        gHighlight = toBuffer(joinKeywords(gWork.highlightKeywords))
        gExclude = toBuffer(joinKeywords(gWork.globalFilters))
        gStatus = "Imported. Press OK, then OK in Settings to apply it (Cancel discards it).")
  endCard()
  drawNetworkCard(ContentY + 132)

proc drawContents(dialog: GlassDialog) =
  if beginTabBar("##tabs", 16, TabBarY):
    if beginTab("Appearance##looks"):
      drawAppearanceTab(dialog); endTab()
    if beginTab("Keywords##keywords"):
      drawKeywordsTab(); endTab()
    if beginTab("Performance##perf"):
      drawPerformanceTab(); endTab()
    if beginTab("System##system"):
      drawSystemTab(dialog); endTab()
    endTabBar()

  cursor(18, StatusY); help(gStatus, ClientWidth.float32 - 36)

  cursor(ClientWidth.float32 - 14 - 90 - 8 - 84, ClientHeight.float32 - 14 - 32)
  if button("OK", 84, 32):
    gWork = collect()
    gAccepted = true
    dialog.requestClose()
  sameLine()
  if button("Cancel", 90, 32): dialog.requestClose()

proc showAdvancedSettingsDialog*(owner: HWND, cfg: Config, onDone: AdvancedDone) =
  ## Opens the dialog and returns at once (the program's message loop runs it). `onDone(accepted, cfg)` is
  ## called when it is gone; `cfg` is the edited copy and only meaningful when `accepted`.
  if gOpen: return
  gOpen = true
  gWork = cfg
  gWork.autostart = isAutostart()   # the registry is the truth
  gOnDone = onDone
  gAccepted = false
  gStatus = ""
  gUserAgent = toBuffer(cfg.userAgent, TextCapacity)
  gProxy = toBuffer(cfg.proxyServer, TextCapacity)
  gHighlight = toBuffer(joinKeywords(cfg.highlightKeywords))
  gExclude = toBuffer(joinKeywords(cfg.globalFilters))
  discard openGlassDialog(owner, DLG_TITLE, ClientWidth, ClientHeight, 60, true, drawContents,
                          onClosed = proc () =
                            gOpen = false
                            if not gOnDone.isNil: gOnDone(gAccepted, gWork))
