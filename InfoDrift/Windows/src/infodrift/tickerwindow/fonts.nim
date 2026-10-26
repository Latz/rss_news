## Font construction: the DirectWrite text formats used for drawing and
## measuring, and the fixed-size GDI font used only by the tooltip.

import std/locks
import winim/lean
import ./state
import ./gpu
import ./segments

const TooltipFontPx = 12  # fixed tooltip text size, independent of the ticker font size

proc buildGdiFontPx(family: string, pixelHeight: int): HFONT =
  ## GDI font of a fixed pixel height (negative height = character height, not
  ## cell height); falls back to Segoe UI when no family is configured.
  let familyNameWide = newWideCString(if family.len > 0: family else: "Segoe UI")
  CreateFontW(-pixelHeight.int32, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
    CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, familyNameWide)

proc freeFonts*(state: var TickerState) =
  ## Releases the three DirectWrite formats (call once on shutdown; the GDI
  ## tooltip font is freed by its owner).
  release(state.dwFmt); release(state.dwFmtBold); release(state.dwFmtCenter)

proc applyFont*(state: var TickerState) =
  ## Creates the new formats first, swaps them in under gSegLock, and only then
  ## frees the old ones -- the render thread reads them only under that lock.
  let famName = if state.fontFamily.len > 0: state.fontFamily else: "Segoe UI"
  let sizePx  = state.fontPointSize.float32 * 96 / 72   # points -> DIPs (= px at 96 dpi)
  # regular, bold (feed-name prefix) and centred (e.g. loading text) variants
  let format       = createFormat(famName, false, sizePx, false)
  let boldFormat   = createFormat(famName, true,  sizePx, false)
  let centerFormat = createFormat(famName, false, sizePx, true)
  let hFont        = buildGdiFontPx(famName, TooltipFontPx)

  # Line height -> window height
  var lineHeight = 0.0'f32
  var baselineY  = 0.0'f32
  var probe = createLayout(format, [uint16('A'), 0], 100000, 10000)
  if probe != nil:
    lineHeight = metrics(probe).height
    baselineY  = baseline(probe)
    release(probe)

  # Scales with font size so the separator stays visible at any text size;
  # drawn as a plain filled circle rather than a font glyph, so its position
  # is exact pixel math instead of font metrics.
  let dotRadius = max(2, state.fontPointSize div 4)

  # remember the previous objects so they can be freed after the swap
  var oldFmt = state.dwFmt; var oldBold = state.dwFmtBold; var oldCenter = state.dwFmtCenter
  let oldHFont = state.hFont

  acquire(gSegLock)   # the render thread reads these fields only under this lock
  state.dwFmt       = format
  state.dwFmtBold   = boldFormat
  state.dwFmtCenter = centerFormat
  state.hFont       = hFont
  state.winH        = int32(lineHeight) + VertPadPx
  state.dotRadius   = dotRadius
  # text is vertically centred in the window; the dot sits at half the cap height above the baseline (~0.72 em)
  state.dotCy       = (state.winH.float32 - lineHeight) / 2 + baselineY - sizePx * 0.36
  state.separatorW  = dotRadius * 2 + 30   # dot plus 15px space on each side
  inc state.fontGen   # invalidates the cached text widths in segments.nim
  release(gSegLock)

  release(oldFmt); release(oldBold); release(oldCenter)
  if oldHFont != HFONT(0): discard DeleteObject(cast[HGDIOBJ](oldHFont))

  # resize the live window to the new line height (position/z-order unchanged) and re-measure
  if state.hwnd != HWND(0):
    discard SetWindowPos(state.hwnd, HWND(0), 0, 0, state.winW, state.winH,
                          SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
    rebuildSegments(state)
