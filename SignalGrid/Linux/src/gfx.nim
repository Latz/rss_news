## Cairo + Pango drawing for SignalGrid on Linux: the same immediate-mode API as Windows/src/gfx.nim (Direct2D),
## a monospace cell grid (`cw` x `rh`) and a few primitives. The GTK draw callback hands over the frame's cairo
## context with `gfxSetContext`; nothing is drawn outside it.
import std/[math, tables, strutils]
import gtk4, gtkextra
import color
export color

var
  cr: pointer                   # cairo context of the frame being drawn
  ctx: pointer                  # PangoContext (no cairo context needed for metrics)
  cw*, rh*, tOff*: float32      ## cell width, row height, text y-offset inside a row
  fontName: string
  fontPx: float32
  descR, descB: pointer         # regular / bold font descriptions
  layouts: Table[string, pointer]

proc clearLayouts() =
  for _, layout in layouts.pairs: g_object_unref(layout)
  layouts.clear()

proc hasFamily(name: string): bool =
  var fams: pointer
  var n: cint
  pango_font_map_list_families(pango_cairo_font_map_get_default(), addr fams, addr n)
  if fams == nil: return false
  let arr = cast[ptr UncheckedArray[pointer]](fams)
  for i in 0 ..< n.int:
    if cmpIgnoreCase($pango_font_family_get_name(arr[i]), name) == 0:
      result = true
      break
  g_free(fams)

proc mkDesc(family: string, bold: bool, px: float32): pointer =
  result = pango_font_description_new()
  pango_font_description_set_family(result, family.cstring)
  pango_font_description_set_weight(result, if bold: PangoWeightBold else: PangoWeightNormal)
  pango_font_description_set_absolute_size(result, px.cdouble * PangoScale)

proc gfxFont*(name: string, px: float32) =
  ## (Re)create the regular/bold fonts and derive the cell metrics.
  clearLayouts()
  if descR != nil: pango_font_description_free(descR)
  if descB != nil: pango_font_description_free(descB)
  if ctx == nil: ctx = pango_font_map_create_context(pango_cairo_font_map_get_default())
  var use = "Monospace"
  for cand in [name, "JetBrains Mono", "Cascadia Mono", "DejaVu Sans Mono", "Liberation Mono", "Monospace"]:
    if cand.len > 0 and hasFamily(cand):
      use = cand
      break
  fontName = use
  fontPx = px
  descR = mkDesc(use, false, px)
  descB = mkDesc(use, true, px)
  let lay = pango_layout_new(ctx)
  pango_layout_set_font_description(lay, descR)
  const probe = "MMMMMMMMMMMMMMMMMMMM"
  pango_layout_set_text(lay, probe, probe.len.cint)
  var ink, logical: PangoRectangle
  pango_layout_get_extents(lay, addr ink, addr logical)
  g_object_unref(lay)
  let w = logical.width.float32 / PangoScale
  let h = logical.height.float32 / PangoScale
  cw = if w > 1: w / 20 else: px * 0.6
  let lineHeight = if h > 1: h else: px * 1.3
  rh = ceil(lineHeight) + 3
  tOff = (rh - lineHeight) / 2

proc gfxName*(): string = fontName

proc gfxInit*(name: string, px: float32): bool =
  gfxFont(name, px)
  true

proc gfxSetContext*(cairoContext: pointer) = cr = cairoContext

proc gfxHasTarget*(): bool = cr != nil
proc gfxEnsureTarget*(): bool = cr != nil
proc gfxDropTarget*() = discard
proc gfxBegin*() = discard
proc gfxEnd*(): bool = true

proc setSource(color: Color) = cairo_set_source_rgba(cr, color.r, color.g, color.b, color.a)

proc clear*(color: Color) =
  cairo_set_operator(cr, CairoOperatorSource)
  setSource(color)
  cairo_paint(cr)
  cairo_set_operator(cr, CairoOperatorOver)

proc fillRect*(x, y, w, h: float32, color: Color) =
  if w <= 0 or h <= 0: return
  setSource(color)
  cairo_rectangle(cr, x, y, w, h)
  cairo_fill(cr)

proc strokeRect*(x, y, w, h: float32, color: Color) =
  setSource(color)
  cairo_set_line_width(cr, 1)
  cairo_rectangle(cr, x + 0.5, y + 0.5, w - 1, h - 1)
  cairo_stroke(cr)

proc dot*(cx, cy, radius: float32, color: Color) =
  setSource(color)
  cairo_new_path(cr)
  cairo_arc(cr, cx, cy, radius, 0, 2 * PI)
  cairo_fill(cr)

proc layoutFor(text: string, bold: bool): pointer =
  ## Pango builds and shapes a layout per string; layouts are cached by (weight, string).
  let key = (if bold: "B" else: "R") & text
  result = layouts.getOrDefault(key, nil)
  if result == nil:
    if layouts.len >= 800: clearLayouts()
    result = pango_layout_new(ctx)
    pango_layout_set_font_description(result, if bold: descB else: descR)
    pango_layout_set_text(result, text.cstring, text.len.cint)
    layouts[key] = result
  pango_cairo_update_layout(cr, result)

proc text*(x, y: float32, label: string, color: Color, bold = false) =
  ## `y` is the top of the row; the text is vertically centred inside `rh`.
  if label.len == 0: return
  let lay = layoutFor(label, bold)
  setSource(color)
  cairo_move_to(cr, x, y + tOff)
  pango_cairo_show_layout(cr, lay)

proc textR*(xRight, y: float32, label: string, color: Color, bold = false) =
  ## Right-aligned (monospace: width == runes * cw).
  var n = 0
  for ch in label:
    if (ch.ord and 0xC0) != 0x80: inc n
  text(xRight - n.float32 * cw, y, label, color, bold)

proc hline*(x, y, w: float32, color: Color) = fillRect(x, y, w, 1, color)
proc vline*(x, y, h: float32, color: Color) = fillRect(x, y, 1, h, color)

proc clipPush*(x, y, w, h: float32) =
  cairo_save(cr)
  cairo_rectangle(cr, x, y, w, h)
  cairo_clip(cr)

proc clipPop*() = cairo_restore(cr)
