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

proc circlePath(cx, cy, box: float32) =
  cairo_new_path(cr)
  cairo_arc(cr, cx, cy, box, 0, 2 * PI)

proc fillCircle*(cx, cy, box: float32, color: Color) =
  setColor(color)
  circlePath(cx, cy, box)
  cairo_fill(cr)

proc strokeCircle*(cx, cy, box, width: float32, color: Color) =
  setColor(color)
  cairo_set_line_width(cr, width)
  circlePath(cx, cy, box)
  cairo_stroke(cr)

proc line*(x0, y0, x1, y1, width: float32, color: Color) =
  setColor(color)
  cairo_set_line_width(cr, width)
  cairo_new_path(cr)
  cairo_move_to(cr, x0, y0)
  cairo_line_to(cr, x1, y1)
  cairo_stroke(cr)

proc pushClip*(box: Box) =
  cairo_save(cr)
  cairo_new_path(cr)
  cairo_rectangle(cr, box.left, box.top, box.right - box.left, box.bottom - box.top)
  cairo_clip(cr)

proc popClip*() = cairo_restore(cr)

proc layoutFor(text: string, font: FontId, w, h: float32): pointer =
  let key = $ord(font) & ":" & $int(w) & "x" & $int(h) & ":" & text
  result = layouts.getOrDefault(key)
  if result != nil: return
  if layouts.len > 3000:
    for _, layout in layouts.pairs: g_object_unref(layout)
    layouts.clear()
  result = pango_layout_new(ctx)
  let spec = specs[font]
  pango_layout_set_font_description(result, descs[font])
  pango_layout_set_text(result, text.cstring, text.len.cint)
  pango_layout_set_alignment(result, spec.align)
  pango_layout_set_ellipsize(result, PangoEllipsizeEnd)
  pango_layout_set_width(result, cint(w * PangoScale))
  if spec.wrap:
    pango_layout_set_wrap(result, PangoWrapWordChar)
    pango_layout_set_height(result, cint(h * PangoScale))   # ellipsis on the last line that fits
  else:
    pango_layout_set_single_paragraph_mode(result, TrueC)
  layouts[key] = result

proc drawText*(text: string, font: FontId, box: Box, color: Color) =
  if text.len == 0: return
  let w = box.right - box.left
  let h = box.bottom - box.top
  if w <= 0 or h <= 0: return
  let layout = layoutFor(text, font, w, h)
  setColor(color)
  pushClip(box)                      # like DirectWrite's CLIP option: nothing leaves the box
  cairo_move_to(cr, box.left, box.top)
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
