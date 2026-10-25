## The Settings window in the glass style (glassui, Dear ImGui), like Newsboard's. Modeless: it returns at once and the
## program's message loop runs it. Calls onSave with the updated Config on Apply/OK and with the original one on
## Cancel/close, so the caller can revert any live preview; onPreview gets live changes (theme, opacity).
## The sub-dialogs that block (feed manager, font and colour pickers) run after the current frame is drawn.

import winim/lean
import winim/inc/commdlg   # ChooseFontW, TCHOOSEFONTW
import ../config           # Config and its enums
import ../theme            # applyThemePreset
import ../../glassui/[glassdialog, imguilite]
import ./wincontrols       # darkDialogHook
import ./[advanceddialog, feedmanager, settingslogic]

const
  DLG_TITLE    = "InfoDrift Settings"
  ClientWidth  = 540'i32
  ClientHeight = 470'i32
  TabBarY      = 50'f32
  ContentY     = 88'f32
  CardX        = 14'f32
  CardWidth    = 512'f32
  FieldX       = 190'f32
  StatusY      = ContentY + 290'f32

  # ChooseFont flags
  CF_SCREENFONTS         = 0x00000001'i32   # list screen fonts
  CF_INITTOLOGFONTSTRUCT = 0x00000040'i32   # preselect the font in lpLogFont
  CF_NOVERTFONTS         = 0x01000000'i32   # hide vertical (@-prefixed) fonts

let
  themeNames = @["System Default", "Dark Minimal", "Paper & Ink", "Cyberpunk",   # order = ThemeKind
                 "Solarized Dark", "Solarized Light", "Nord", "Dracula", "Gruvbox", "Custom"]
  timestampNames = @["None", "Added time", "Publish time"]                        # order = TimestampMode

var
  gOpen: bool
  gDialog: GlassDialog
  gOriginal: Config       # baseline Cancel/close reverts to; moved forward by Apply
  gCfg: Config            # working copy, edited by the widgets
  gTheme, gTimestamp, gOpacity: int   # combo indices and the slider's percent
  gStatus: string
  gAccepted: bool
  gOnSave: proc(cfg: Config) {.closure.}
  gOnPreview: proc(cfg: Config) {.closure.}

proc collect(): Config =
  ## The edited values as a Config, in range.
  result = gCfg
  result.themeKind     = ThemeKind(clamp(gTheme, 0, ord(high(ThemeKind))))
  result.timestampMode = TimestampMode(clamp(gTimestamp, 0, ord(high(TimestampMode))))
  result.windowOpacity = percentToOpacity(gOpacity)
  clampSettings(result)

proc load(cfg: Config) =
  ## Puts a Config into the widgets' state.
  gCfg = cfg
  gTheme = ord(cfg.themeKind)
  gTimestamp = ord(cfg.timestampMode)
  gOpacity = opacityToPercent(cfg.windowOpacity)

proc preview() =
  if not gOnPreview.isNil: gOnPreview(collect())

proc label(text: string, y: float32) =
  cursor(14, y + 5)
  imguilite.text(text)

proc fontLabel(): string =
  (if gCfg.fontFamily.len > 0: gCfg.fontFamily else: "Segoe UI") & ", " & $gCfg.fontPointSize & "pt"

proc utf8Of(face: openArray[WCHAR]): string =
  ## A UTF-16 font face name as a UTF-8 string (BMP only; font names need no surrogate pairs).
  for unit in face:
    if unit == 0: break
    let codeUnit = unit.int
    if codeUnit < 0x80: result.add(char(codeUnit))
    elif codeUnit < 0x800:
      result.add(char(0xC0 or (codeUnit shr 6))); result.add(char(0x80 or (codeUnit and 0x3F)))
    else:
      result.add(char(0xE0 or (codeUnit shr 12)))
      result.add(char(0x80 or ((codeUnit shr 6) and 0x3F)))
      result.add(char(0x80 or (codeUnit and 0x3F)))

proc chooseFont(hwnd: HWND) =
  ## ChooseFont, preselected with the current font; the result goes into gCfg.
  var logFont: LOGFONTW
  let family = newWideCString(if gCfg.fontFamily.len > 0: gCfg.fontFamily else: "Segoe UI")
  copyMem(addr logFont.lfFaceName[0], unsafeAddr family[0], min(family.len + 1, LF_FACESIZE) * sizeof(WCHAR))
  # negative lfHeight = character height in pixels, converted from points at the screen DPI
  let screenDc = GetDC(hwnd)
  logFont.lfHeight = -MulDiv(gCfg.fontPointSize.int32, GetDeviceCaps(screenDc, LOGPIXELSY), 72)
  discard ReleaseDC(hwnd, screenDc)
  var opts: TCHOOSEFONTW
  opts.lStructSize = DWORD(sizeof(TCHOOSEFONTW))
  opts.hwndOwner   = hwnd
  opts.lpLogFont   = addr logFont
  opts.Flags       = DWORD(CF_SCREENFONTS or CF_INITTOLOGFONTSTRUCT or CF_NOVERTFONTS or CF_ENABLEHOOK)
  opts.lpfnHook    = darkDialogHook   # makes the font dialog follow dark mode
  if ChooseFontW(addr opts) != 0:
    gCfg.fontFamily = utf8Of(logFont.lfFaceName)
    gCfg.fontPointSize = max(6, opts.iPointSize div 10)   # iPointSize is in 1/10 pt
    preview()

proc manageFeeds(hwnd: HWND) =
  ## The manager edits copies; they are adopted only if it was confirmed.
  let cfg = collect()
  showFeedManagerDialog(hwnd, cfg.feeds, cfg.globalFilters, cfg.highlightKeywords, cfg.feedTimeoutSec,
                        cfg.userAgent, cfg.proxyServer,
                        proc (accepted: bool, feeds: seq[FeedConfig], globalFilters, highlightKeywords: seq[string]) =
    if not accepted or not gOpen: return
    gCfg.feeds = feeds
    gCfg.globalFilters = globalFilters
    gCfg.highlightKeywords = highlightKeywords)

proc drawGeneralTab(dialog: GlassDialog) =
  if beginCard("##general", CardX, ContentY, CardWidth, 276):
    cursor(14, 12); textMuted("General")
    label("Feeds", 38)
    cursor(FieldX, 37)
    if button("Manage feeds...", 160, 28):
      dialog.runAfterFrame(proc () = manageFeeds(dialog.hwnd))
    label("Refresh interval (min)", 74)
    cursor(FieldX, 74); itemWidth(110); discard spin("##refresh", gCfg.refreshIntervalMinutes, 1, 1440)
    label("Scroll speed (px/sec)", 106)
    cursor(FieldX, 106); itemWidth(110); discard spin("##speed", gCfg.scrollSpeedPxPerSec, 1, 2000)
    label("Max items per feed", 138)
    cursor(FieldX, 138); itemWidth(110); discard spin("##maxitems", gCfg.maxItemsPerFeed, 1, 500)
    label("Min items per feed", 170)
    cursor(FieldX, 170); itemWidth(110); discard spin("##minitems", gCfg.minItemsPerFeed, 0, 500)
    label("Timestamp display", 202)
    cursor(FieldX, 202); itemWidth(160); discard combo("##timestamp", timestampNames, gTimestamp)
    cursor(14, 238); discard checkbox("Always on top", gCfg.alwaysOnTop)
  endCard()

proc drawAppearanceTab(dialog: GlassDialog) =
  if beginCard("##appearance", CardX, ContentY, CardWidth, 276):
    cursor(14, 12); textMuted("Appearance")
    label("Font", 38)
    cursor(FieldX, 43); imguilite.text(fontLabel())
    cursor(FieldX + 190, 36)
    if button("Change...", 100, 28):
      dialog.runAfterFrame(proc () = chooseFont(dialog.hwnd))
    label("Theme", 74)
    cursor(FieldX, 74); itemWidth(180)
    if combo("##theme", themeNames, gTheme):
      # a preset's colours go into the custom colour fields; the ticker and the dialogs follow at once
      gCfg = collect()
      applyThemePreset(gCfg.themeKind, gCfg)
      preview()
    label("Opacity", 106)
    cursor(FieldX, 106); itemWidth(250)
    if slider("##opacity", gOpacity, 10, 100): preview()
    label("Dim after", 138)
    cursor(FieldX, 138); itemWidth(100); discard spin("##days", gCfg.oldAfterDays, 0, 3650)
    cursor(FieldX + 112, 143); imguilite.text("days")
    cursor(FieldX + 160, 138); itemWidth(100); discard spin("##hours", gCfg.oldAfterHours, 0, 24 * 31)
    cursor(FieldX + 272, 143); imguilite.text("hours")
    cursor(14, 178); discard checkbox("Remove old items", gCfg.removeOldItems)
    cursor(14, 202); help("Instead of only dimming them.", CardWidth - 28)
  endCard()

proc openAdvanced(dialog: GlassDialog) =
  var current = collect()
  applyThemePreset(current.themeKind, current)   # the swatches show the active preset colours
  showAdvancedSettingsDialog(dialog.hwnd, current, proc (accepted: bool, edited: Config) =
    if not accepted or not gOpen: return
    load(edited)           # also flips the theme to Custom after a colour edit
    preview())

proc drawContents(dialog: GlassDialog) =
  if beginTabBar("##tabs", 16, TabBarY):
    if beginTab("General##general"):
      drawGeneralTab(dialog); endTab()
    if beginTab("Appearance##appearance"):
      drawAppearanceTab(dialog); endTab()
    endTabBar()

  cursor(18, StatusY); help(gStatus, ClientWidth.float32 - 36)

  let footerY = ClientHeight.float32 - 14 - 32
  cursor(14, footerY)
  if button("Advanced...", 120, 32): dialog.runAfterFrame(proc () = openAdvanced(dialog))
  cursor(ClientWidth.float32 - 14 - 90 - 8 - 90 - 8 - 84, footerY)
  if button("OK", 84, 32):
    gOnSave(collect())
    gAccepted = true
    dialog.requestClose()
  sameLine()
  if button("Cancel", 90, 32): dialog.requestClose()
  sameLine()
  if button("Apply", 90, 32):
    let applied = collect()
    gOriginal = applied   # the new baseline: Cancel won't revert past this point
    load(applied)
    gOnSave(applied)
    gStatus = "Applied ✓"

proc showSettingsDialog*(owner: HWND, cfg: Config,
                          onSave:    proc(cfg: Config) {.closure.},
                          onPreview: proc(cfg: Config) {.closure.} = nil) =
  ## Opens the dialog (modeless). onSave gets the new config on Apply/OK and the original one on
  ## Cancel/close; onPreview gets live changes (theme, opacity, ...).
  if gOpen:   # only one settings window at a time: bring the existing one to the front
    if gDialog != nil: discard SetForegroundWindow(gDialog.hwnd)
    return
  gOpen = true
  gOriginal = cfg
  load(cfg)
  gOnSave = onSave
  gOnPreview = onPreview
  gAccepted = false
  gStatus = ""
  gDialog = openGlassDialog(owner, DLG_TITLE, ClientWidth, ClientHeight, 60, false, drawContents,
                            onClosed = proc () =
                              gOpen = false
                              gDialog = nil
                              if not gAccepted: gOnSave(gOriginal))   # Cancel/close: undo any live preview
