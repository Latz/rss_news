## Cairo + Pango drawing for common/src/app.nim on Linux: the immediate-mode primitives the Windows side gets from
## Direct2D/DirectWrite (Windows/src/gfx.nim). The GTK draw callback hands over the frame's cairo context with
## `gfxSetContext`; nothing is drawn outside it. Pango layouts are cached per (font, size of the box, text).
import std/[math, tables, strutils]
import gtk4, gtkextra
import uitypes

type FontSpec = object
  size: float
  weight: cint
  align: cint
  wrap: bool

const specs: array[FontId, FontSpec] = [
  fTitle: FontSpec(size: 13, weight: 600, align: PangoAlignLeft, wrap: true),
  fBody: FontSpec(size: 12, weight: 400, align: PangoAlignLeft, wrap: true),
  fSmall: FontSpec(size: 11.5, weight: 400, align: PangoAlignLeft, wrap: true),
  fAxisL: FontSpec(size: 11, weight: 400, align: PangoAlignLeft, wrap: false),
  fTitleC: FontSpec(size: 13, weight: 600, align: PangoAlignCenter, wrap: true),
  fAxisC: FontSpec(size: 11, weight: 400, align: PangoAlignCenter, wrap: false),
  fAxisR: FontSpec(size: 11, weight: 400, align: PangoAlignRight, wrap: false),
  fQuad: FontSpec(size: 11, weight: 600, align: PangoAlignLeft, wrap: false),
  fBig: FontSpec(size: 28, weight: 600, align: PangoAlignLeft, wrap: false),
  fHead: FontSpec(size: 18, weight: 600, align: PangoAlignLeft, wrap: false),
  fRow: FontSpec(size: 13, weight: 600, align: PangoAlignLeft, wrap: false),
  fRowN: FontSpec(size: 13, weight: 400, align: PangoAlignLeft, wrap: false)]

var
  cr: pointer                   # cairo context of the frame being drawn
  ctx: pointer                  # PangoContext
  descs: array[FontId, pointer]
  layouts: Table[string, pointer]
  iconSurface: pointer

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
  for f in FontId:
    let d = pango_font_description_new()
    pango_font_description_set_family(d, family.cstring)
    pango_font_description_set_weight(d, specs[f].weight)
    pango_font_description_set_absolute_size(d, specs[f].size * PangoScale)
    descs[f] = d

proc gfxSetContext*(context: pointer) =
  cr = context
  if ctx == nil: initFonts()

proc setGlass*(on: bool): bool = false
  ## No blur-behind window on Linux.

proc beginFrame*(bg: Color): bool =
  if cr == nil: return false
  cairo_set_operator(cr, CairoOperatorSource)
  cairo_set_source_rgba(cr, bg.r, bg.g, bg.b, bg.a)
  cairo_paint(cr)
  cairo_set_operator(cr, CairoOperatorOver)
  true

proc endFrame*(): bool = true

proc setColor(c: Color) = cairo_set_source_rgba(cr, c.r, c.g, c.b, c.a)

proc roundPath(r: Box, rad: float32) =
  let x = r.left.cdouble
  let y = r.top.cdouble
  let w = (r.right - r.left).cdouble
  let h = (r.bottom - r.top).cdouble
  let rr = min(rad.cdouble, min(w, h) / 2)
  cairo_new_sub_path(cr)
  cairo_arc(cr, x + w - rr, y + rr, rr, -PI / 2, 0)
  cairo_arc(cr, x + w - rr, y + h - rr, rr, 0, PI / 2)
  cairo_arc(cr, x + rr, y + h - rr, rr, PI / 2, PI)
  cairo_arc(cr, x + rr, y + rr, rr, PI, 3 * PI / 2)
  cairo_close_path(cr)

proc fill*(r: Box, rad: float32, c: Color) =
  setColor(c)
  if rad > 0: roundPath(r, rad) else: cairo_rectangle(cr, r.left, r.top, r.right - r.left, r.bottom - r.top)
  cairo_fill(cr)

proc stroke*(r: Box, rad, width: float32, c: Color) =
  setColor(c)
  cairo_set_line_width(cr, width)
  roundPath(r, rad)
  cairo_stroke(cr)

proc circlePath(cx, cy, r: float32) =
  cairo_new_path(cr)
  cairo_arc(cr, cx, cy, r, 0, 2 * PI)

proc fillCircle*(cx, cy, r: float32, c: Color) =
  setColor(c)
  circlePath(cx, cy, r)
  cairo_fill(cr)

proc strokeCircle*(cx, cy, r, width: float32, c: Color) =
  setColor(c)
  cairo_set_line_width(cr, width)
  circlePath(cx, cy, r)
  cairo_stroke(cr)

proc line*(x0, y0, x1, y1, width: float32, c: Color) =
  setColor(c)
  cairo_set_line_width(cr, width)
  cairo_new_path(cr)
  cairo_move_to(cr, x0, y0)
  cairo_line_to(cr, x1, y1)
  cairo_stroke(cr)

proc pushClip*(r: Box) =
  cairo_save(cr)
  cairo_new_path(cr)
  cairo_rectangle(cr, r.left, r.top, r.right - r.left, r.bottom - r.top)
  cairo_clip(cr)

proc popClip*() = cairo_restore(cr)

proc layoutFor(s: string, font: FontId, w, h: float32): pointer =
  let key = $ord(font) & ":" & $int(w) & "x" & $int(h) & ":" & s
  result = layouts.getOrDefault(key)
  if result != nil: return
  if layouts.len > 3000:
    for _, v in layouts.pairs: g_object_unref(v)
    layouts.clear()
  result = pango_layout_new(ctx)
  let sp = specs[font]
  pango_layout_set_font_description(result, descs[font])
  pango_layout_set_text(result, s.cstring, s.len.cint)
  pango_layout_set_alignment(result, sp.align)
  pango_layout_set_ellipsize(result, PangoEllipsizeEnd)
  pango_layout_set_width(result, cint(w * PangoScale))
  if sp.wrap:
    pango_layout_set_wrap(result, PangoWrapWordChar)
    pango_layout_set_height(result, cint(h * PangoScale))   # ellipsis on the last line that fits
  else:
    pango_layout_set_single_paragraph_mode(result, TrueC)
  layouts[key] = result

proc drawText*(s: string, font: FontId, r: Box, c: Color) =
  if s.len == 0: return
  let w = r.right - r.left
  let h = r.bottom - r.top
  if w <= 0 or h <= 0: return
  let layout = layoutFor(s, font, w, h)
  setColor(c)
  pushClip(r)                      # like DirectWrite's CLIP option: nothing leaves the box
  cairo_move_to(cr, r.left, r.top)
  pango_cairo_update_layout(cr, layout)
  pango_cairo_show_layout(cr, layout)
  popClip()

proc drawBgra*(data: string, size: int, dest: Box) =
  ## Premultiplied BGRA pixels (size x size), the same bytes Direct2D takes; cached after the first call.
  if iconSurface == nil:
    iconSurface = cairo_image_surface_create(CairoFormatArgb32, size.cint, size.cint)
    let stride = cairo_image_surface_get_stride(iconSurface)
    let px = cairo_image_surface_get_data(iconSurface)
    cairo_surface_flush(iconSurface)
    for y in 0 ..< size:
      copyMem(addr px[y * stride], unsafeAddr data[y * size * 4], size * 4)
    cairo_surface_mark_dirty(iconSurface)
  cairo_save(cr)
  cairo_translate(cr, dest.left, dest.top)
  cairo_scale(cr, (dest.right - dest.left) / size.float32, (dest.bottom - dest.top) / size.float32)
  cairo_set_source_surface(cr, iconSurface, 0, 0)
  cairo_paint(cr)
  cairo_restore(cr)
