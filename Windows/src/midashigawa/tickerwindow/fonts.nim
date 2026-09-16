## Font construction: the GDI+ fonts used for drawing and the fixed-size
## GDI font used only by the tooltip.

import std/locks
import winim/lean
import winim/inc/gdiplus
import ./state
import ./segments

proc freeGpFonts*(s: var TickerState) =
  if s.gpFont     != nil: discard GdipDeleteFont(s.gpFont);           s.gpFont = nil
  if s.gpBoldFont != nil: discard GdipDeleteFont(s.gpBoldFont);       s.gpBoldFont = nil
  if s.gpFontFamily != nil: discard GdipDeleteFontFamily(s.gpFontFamily); s.gpFontFamily = nil

const TooltipFontPx = 12  # fixed tooltip text size, independent of the ticker font size

proc buildGdiFontPx(family: string, pixelHeight: int): HFONT =
  let wfam = newWideCString(if family.len > 0: family else: "Segoe UI")
  CreateFontW(-pixelHeight.int32, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
    CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, wfam)

proc applyFont*(s: var TickerState) =
  ## Creates the new fonts/formats first, swaps them in under gSegLock, and
  ## only then frees the old ones -- the render thread may be mid-draw with them.
  let famName = if s.fontFamily.len > 0: s.fontFamily else: "Segoe UI"
  let wsFam = +$famName; let wfp: LPWSTR = wsFam
  var family: ptr GpFontFamily
  var font, boldFont: ptr GpFont
  discard GdipCreateFontFamilyFromName(wfp, nil, addr family)
  discard GdipCreateFont(family, REAL(s.fontPointSize),
                          fontStyleRegular, unitPoint, addr font)
  discard GdipCreateFont(family, REAL(s.fontPointSize),
                          fontStyleBold,    unitPoint, addr boldFont)

  # GenericTypographic (cloned, since the shared instance GDI+ returns must
  # not be mutated) measures tight to the glyphs' actual ink, unlike
  # GdipCreateStringFormat's GenericDefault, which pads every string with
  # extra space reserved for compatibility with old GDI line metrics --
  # confirmed to throw segment boundaries (endX) well past a title's visible
  # end, independent of anything to do with the separator drawn there.
  var genericTypo: ptr GpStringFormat
  discard GdipStringFormatGetGenericTypographic(addr genericTypo)
  var fmt: ptr GpStringFormat
  discard GdipCloneStringFormat(genericTypo, addr fmt)
  discard GdipSetStringFormatFlags(fmt,
    INT(stringFormatFlagsNoWrap or stringFormatFlagsNoClip))
  discard GdipSetStringFormatLineAlign(fmt, stringAlignmentCenter)
  discard GdipSetStringFormatAlign(fmt, stringAlignmentNear)

  var fmtCenter: ptr GpStringFormat
  discard GdipCreateStringFormat(0, 0, addr fmtCenter)
  discard GdipSetStringFormatFlags(fmtCenter, INT(stringFormatFlagsNoWrap))
  discard GdipSetStringFormatLineAlign(fmtCenter, stringAlignmentCenter)
  discard GdipSetStringFormatAlign(fmtCenter, stringAlignmentCenter)

  let hFont = buildGdiFontPx(famName, TooltipFontPx)

  # Line height → window height
  let hdc2 = GetDC(HWND(0))
  var g2: ptr GpGraphics
  discard GdipCreateFromHDC(hdc2, addr g2)
  var lineH: REAL
  discard GdipGetFontHeight(font, g2, addr lineH)
  discard GdipDeleteGraphics(g2)
  discard ReleaseDC(HWND(0), hdc2)

  # Scales with font size so the separator stays visible at any text size;
  # drawn as a plain filled circle (see buildStrip) rather than a font
  # glyph, so its position is exact pixel math instead of font metrics.
  let dotRadius = max(2, s.fontPointSize div 4)

  let oldFamily    = s.gpFontFamily
  let oldFont      = s.gpFont
  let oldBoldFont  = s.gpBoldFont
  let oldFmt       = s.gpFmt
  let oldFmtCenter = s.gpFmtCenter
  let oldHFont     = s.hFont

  acquire(gSegLock)
  s.gpFontFamily = family
  s.gpFont       = font
  s.gpBoldFont   = boldFont
  s.gpFmt        = fmt
  s.gpFmtCenter  = fmtCenter
  s.hFont        = hFont
  s.winH         = int32(lineH) + VertPadPx
  s.dotRadius    = dotRadius
  s.separatorW   = dotRadius * 2 + 20
  release(gSegLock)

  if oldFont      != nil: discard GdipDeleteFont(oldFont)
  if oldBoldFont  != nil: discard GdipDeleteFont(oldBoldFont)
  if oldFamily    != nil: discard GdipDeleteFontFamily(oldFamily)
  if oldFmt       != nil: discard GdipDeleteStringFormat(oldFmt)
  if oldFmtCenter != nil: discard GdipDeleteStringFormat(oldFmtCenter)
  if oldHFont != HFONT(0): discard DeleteObject(cast[HGDIOBJ](oldHFont))

  if s.hwnd != HWND(0):
    discard SetWindowPos(s.hwnd, HWND(0), 0, 0, s.winW, s.winH,
                          SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
    rebuildSegments(s, forceStrip = true)
