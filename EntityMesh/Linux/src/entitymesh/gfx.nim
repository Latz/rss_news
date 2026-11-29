## Cairo + Pango drawing for common/src/entitymesh/app.nim on Linux: the immediate-mode primitives the Windows side gets
## from Direct2D/DirectWrite (Windows/src/entitymesh/gfx.nim). The GTK draw callback hands over the frame's cairo
## context with `gfxSetContext`; nothing is drawn outside it. Pango layouts are cached per (font, text[, box]).
import std/[math, tables, strutils]
import gtk4, gtkextra
import entitymesh/uitypes

type FontSpec = object
  size: float
  weight: cint
  align: cint
  wrap: bool

const specs: array[FontId, FontSpec] = [
  fTitle: FontSpec(size: 16, weight: 600, align: PangoAlignLeft),
  fHead: FontSpec(size: 13, weight: 600, align: PangoAlignLeft),
  fBody: FontSpec(size: 12.5, weight: 400, align: PangoAlignLeft, wrap: true),
  fSmall: FontSpec(size: 11, weight: 400, align: PangoAlignLeft),
  fLabel: FontSpec(size: 11, weight: 400, align: PangoAlignCenter),
  fLabelB: FontSpec(size: 12.5, weight: 600, align: PangoAlignCenter),
  fRight: FontSpec(size: 11, weight: 400, align: PangoAlignRight)]

type Cached = object
  layout: pointer
  w, h: float32                 ## the text's size in pixels (single-line fonts: for the alignment and the clip)

var
  cr: pointer                   # cairo context of the frame being drawn
  ctx: pointer                  # PangoContext
  descs: array[FontId, pointer]
  layouts: Table[string, Cached]
  plain: array[FontId, Table[string, Cached]]   ## the single-line fonts: keyed by the text alone (no key string built per call)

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

proc initFonts() =
  ctx = pango_font_map_create_context(pango_cairo_font_map_get_default())
  var family = "Sans"
  for cand in ["Segoe UI", "Cantarell", "Noto Sans", "Inter", "DejaVu Sans", "Liberation Sans", "Sans"]:
    if hasFamily(cand):
      family = cand
      break
  for font in FontId:
    let description = pango_font_description_new()
    pango_font_description_set_family(description, family.cstring)
    pango_font_description_set_weight(description, specs[font].weight)
    pango_font_description_set_absolute_size(description, specs[font].size * PangoScale)
    descs[font] = description

proc gfxSetContext*(context: pointer) =
  cr = context
  if ctx == nil: initFonts()

proc setGlass*(enabled: bool): bool =
  discard enabled
  result = false
  ## No blur-behind window on Linux.

proc frameOccluded*(): bool = false

proc beginFrame*(background: Color): bool =
  if cr == nil: return false
  cairo_set_operator(cr, CairoOperatorSource)
  cairo_set_source_rgba(cr, background.r, background.g, background.b, background.a)
  cairo_paint(cr)
  cairo_set_operator(cr, CairoOperatorOver)
  true

proc endFrame*(): bool = true

proc setColor(color: Color) = cairo_set_source_rgba(cr, color.r, color.g, color.b, color.a)

proc roundPath(box: Box, rad: float32) =
  let x = box.left.cdouble
  let y = box.top.cdouble
  let w = (box.right - box.left).cdouble
  let h = (box.bottom - box.top).cdouble
  let cornerRadius = min(rad.cdouble, min(w, h) / 2)
  cairo_new_sub_path(cr)
  cairo_arc(cr, x + w - cornerRadius, y + cornerRadius, cornerRadius, -PI / 2, 0)
  cairo_arc(cr, x + w - cornerRadius, y + h - cornerRadius, cornerRadius, 0, PI / 2)
  cairo_arc(cr, x + cornerRadius, y + h - cornerRadius, cornerRadius, PI / 2, PI)
  cairo_arc(cr, x + cornerRadius, y + cornerRadius, cornerRadius, PI, 3 * PI / 2)
  cairo_close_path(cr)

proc fill*(box: Box, rad: float32, color: Color) =
  setColor(color)
  if rad > 0: roundPath(box, rad) else: cairo_rectangle(cr, box.left, box.top, box.right - box.left, box.bottom - box.top)
  cairo_fill(cr)

proc stroke*(box: Box, rad, width: float32, color: Color) =
  setColor(color)
  cairo_set_line_width(cr, width)
  roundPath(box, rad)
  cairo_stroke(cr)

proc circlePath(centerX, centerY, radius: float32) =
  cairo_new_path(cr)
  cairo_arc(cr, centerX, centerY, radius, 0, 2 * PI)

proc fillCircle*(centerX, centerY, r: float32, color: Color) =
  setColor(color)
  circlePath(centerX, centerY, r)
  cairo_fill(cr)

proc strokeCircle*(centerX, centerY, r, width: float32, color: Color) =
  setColor(color)
  cairo_set_line_width(cr, width)
  circlePath(centerX, centerY, r)
  cairo_stroke(cr)

proc line*(x0, y0, x1, y1, width: float32, color: Color) =
  setColor(color)
  cairo_set_line_width(cr, width)
  cairo_new_path(cr)
  cairo_move_to(cr, x0, y0)
  cairo_line_to(cr, x1, y1)
  cairo_stroke(cr)

proc lines*(pts: openArray[float32], width: float32, color: Color) =
  ## Many segments (x0, y0, x1, y1 each) of one width and colour: one path, one stroke.
  if pts.len < 4: return
  setColor(color)
  cairo_set_line_width(cr, width)
  cairo_new_path(cr)
  for k in 0 ..< pts.len div 4:
    cairo_move_to(cr, pts[4 * k], pts[4 * k + 1])
    cairo_line_to(cr, pts[4 * k + 2], pts[4 * k + 3])
  cairo_stroke(cr)

proc fillPolygon*(pts: openArray[float32], color: Color) =
  ## Closed polygon of x,y pairs.
  if pts.len < 6: return
  setColor(color)
  cairo_new_path(cr)
  cairo_move_to(cr, pts[0], pts[1])
  for k in 1 ..< pts.len div 2: cairo_line_to(cr, pts[2 * k], pts[2 * k + 1])
  cairo_close_path(cr)
  cairo_fill(cr)

proc layoutFor(text: string, font: FontId, w, h: float32): Cached =
  let spec = specs[font]
  if not spec.wrap:
    result = plain[font].getOrDefault(text)
    if result.layout != nil: return
  let key = if spec.wrap: $ord(font) & ":" & $int(w) & "x" & $int(h) & ":" & text else: ""
  if spec.wrap:
    result = layouts.getOrDefault(key)
    if result.layout != nil: return
  if layouts.len + plain[font].len > 3000:
    for _, cached in layouts.pairs: g_object_unref(cached.layout)
    layouts.clear()
    for fontId in FontId:
      for _, cached in plain[fontId].pairs: g_object_unref(cached.layout)
      plain[fontId].clear()
  let layout = pango_layout_new(ctx)
  pango_layout_set_font_description(layout, descs[font])
  pango_layout_set_text(layout, text.cstring, text.len.cint)
  if spec.wrap:
    pango_layout_set_alignment(layout, spec.align)
    pango_layout_set_ellipsize(layout, PangoEllipsizeEnd)
    pango_layout_set_width(layout, cint(w * PangoScale))
    pango_layout_set_wrap(layout, PangoWrapWordChar)
    pango_layout_set_height(layout, cint((h + 6) * PangoScale))   # ellipsis on the last line that fits (taller fonts than Segoe UI: some slack)
  else:
    pango_layout_set_single_paragraph_mode(layout, TrueC)   # aligned by hand below, clipped to the box like DirectWrite
  pango_cairo_update_layout(cr, layout)
  var pixelWidth, pixelHeight: cint
  pango_layout_get_pixel_size(layout, addr pixelWidth, addr pixelHeight)
  result = Cached(layout: layout, w: pixelWidth.float32, h: pixelHeight.float32)
  if spec.wrap: layouts[key] = result
  else: plain[font][text] = result

proc drawText*(text: string, font: FontId, box: Box, color: Color) =
  if text.len == 0: return
  let w = box.right - box.left
  let h = box.bottom - box.top
  if w <= 0 or h <= 0: return
  let cached = layoutFor(text, font, w, h)
  var x = box.left
  if not specs[font].wrap:
    case specs[font].align
    of PangoAlignCenter: x = box.left + (w - cached.w) / 2
    of PangoAlignRight: x = box.right - cached.w
    else: discard
  setColor(color)
  let fits = not specs[font].wrap and cached.w <= w and cached.h <= h     # nothing to clip: skip save / clip / restore
  if not fits:
    cairo_save(cr)
    cairo_new_path(cr)
    cairo_rectangle(cr, box.left, box.top, w, h)
    cairo_clip(cr)
  cairo_move_to(cr, x, box.top)
  pango_cairo_update_layout(cr, cached.layout)
  pango_cairo_show_layout(cr, cached.layout)
  if not fits: cairo_restore(cr)

# ---- lead images: not on Linux yet (the card shows the description only)
const ImagesSupported* = false
proc imageHas*(key: string): bool =
  discard key
  result = false
proc imageLoad*(key, path: string, boxW, boxH: float32): bool =
  discard key; discard path; discard boxW; discard boxH
  result = false
proc imageDraw*(key: string, x, y, w, h, rad, alpha: float32) =
  discard key; discard x; discard y; discard w; discard h; discard rad; discard alpha
