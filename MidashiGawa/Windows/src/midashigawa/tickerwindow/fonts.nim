## Font construction: the DirectWrite text formats used for drawing and
## measuring, and the fixed-size GDI font used only by the tooltip.

import std/locks
import winim/lean
import ./state
import ./gpu
import ./segments

const TooltipFontPx = 12  # fixed tooltip text size, independent of the ticker font size

proc buildGdiFontPx(family: string, pixelHeight: int): HFONT =
  let familyNameWide = newWideCString(if family.len > 0: family else: "Segoe UI")
  CreateFontW(-pixelHeight.int32, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
    CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, familyNameWide)

proc freeFonts*(s: var TickerState) =
  release(s.dwFmt); release(s.dwFmtBold); release(s.dwFmtCenter)

proc applyFont*(s: var TickerState) =
  ## Creates the new formats first, swaps them in under gSegLock, and only then
  ## frees the old ones -- the render thread reads them only under that lock.
  let famName = if s.fontFamily.len > 0: s.fontFamily else: "Segoe UI"
  let sizePx  = s.fontPointSize.float32 * 96 / 72   # points -> DIPs (= px at 96 dpi)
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
  let dotRadius = max(2, s.fontPointSize div 4)

  var oldFmt = s.dwFmt; var oldBold = s.dwFmtBold; var oldCenter = s.dwFmtCenter
  let oldHFont = s.hFont

  acquire(gSegLock)
  s.dwFmt       = format
  s.dwFmtBold   = boldFormat
  s.dwFmtCenter = centerFormat
  s.hFont       = hFont
  s.winH        = int32(lineHeight) + VertPadPx
  s.dotRadius   = dotRadius
  # text is vertically centred in the window; the dot sits at half the cap height above the baseline (~0.72 em)
  s.dotCy       = (s.winH.float32 - lineHeight) / 2 + baselineY - sizePx * 0.36
  s.separatorW  = dotRadius * 2 + 30
  inc s.fontGen
  release(gSegLock)

  release(oldFmt); release(oldBold); release(oldCenter)
  if oldHFont != HFONT(0): discard DeleteObject(cast[HGDIOBJ](oldHFont))

  if s.hwnd != HWND(0):
    discard SetWindowPos(s.hwnd, HWND(0), 0, 0, s.winW, s.winH,
                          SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
    rebuildSegments(s)
