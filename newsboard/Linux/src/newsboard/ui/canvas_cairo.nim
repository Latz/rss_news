## The Cairo / Pango canvas of the board view (see common/ui/boardview.nim for the primitives it needs), and the
## decoding of article pictures with GdkPixbuf. `app_gtk.nim` gives it the cairo context of each frame.

import std/[tables, math]
import gtk4
import ui/[boardtypes, layout]

type
  FontSpec = object
    sizePx: float
    bold, wrap: bool

  CairoCanvas* = object
    cr*: pointer                          ## the context of the frame being drawn
    colors*: array[Brush, BrushSpec]      ## set from the palette (themecolors.brushSpecs)
    opaque*: bool                         ## no compositor: the surface cannot be translucent
    groupAlpha: float32                   ## the opacity `popOpacity` paints the group with
    images: Table[string, pointer]        ## cairo surfaces by url and size

const
  MaxCairoImages = 24
  FontFamily = "Sans"
  Fonts: array[FontRole, FontSpec] = [
    frTab:    FontSpec(sizePx: 14),
    frTitle:  FontSpec(sizePx: 21, bold: true, wrap: true),
    frTitleSmall: FontSpec(sizePx: 17, bold: true, wrap: true),
    frBody:   FontSpec(sizePx: 14.5, wrap: true),
    frSmall:  FontSpec(sizePx: 12),
    frRow:    FontSpec(sizePx: 14.5),
    frBadge:  FontSpec(sizePx: 11, bold: true),
    frStatus: FontSpec(sizePx: 11.5)]

proc setColor(canvas: CairoCanvas, brush: Brush) =
  let spec = canvas.colors[brush]
  cairo_set_source_rgba(canvas.cr, ((spec.rgb shr 16) and 0xFF).float / 255, ((spec.rgb shr 8) and 0xFF).float / 255,
                        (spec.rgb and 0xFF).float / 255, spec.alpha)

proc roundedPath(cairoContext: pointer, left, top, right, bottom, radius: float32) =
  let cornerRadius = max(0'f32, min(radius, min((right - left) / 2, (bottom - top) / 2)))
  cairo_new_sub_path(cairoContext)
  cairo_arc(cairoContext, right - cornerRadius, top + cornerRadius, cornerRadius, -PI / 2, 0)
  cairo_arc(cairoContext, right - cornerRadius, bottom - cornerRadius, cornerRadius, 0, PI / 2)
  cairo_arc(cairoContext, left + cornerRadius, bottom - cornerRadius, cornerRadius, PI / 2, PI)
  cairo_arc(cairoContext, left + cornerRadius, top + cornerRadius, cornerRadius, PI, 3 * PI / 2)
  cairo_close_path(cairoContext)

# ---------------------------------------------------------------- primitives of the board view

proc fillRect*(canvas: var CairoCanvas, left, top, right, bottom: float32, brush: Brush) =
  setColor(canvas, brush)
  cairo_rectangle(canvas.cr, left, top, right - left, bottom - top)
  cairo_fill(canvas.cr)

proc fillRoundedRect*(canvas: var CairoCanvas, left, top, right, bottom, radius: float32, brush: Brush) =
  setColor(canvas, brush)
  roundedPath(canvas.cr, left, top, right, bottom, radius)
  cairo_fill(canvas.cr)

proc strokeRoundedRect*(canvas: var CairoCanvas, left, top, right, bottom, radius: float32, brush: Brush) =
  setColor(canvas, brush)
  roundedPath(canvas.cr, left, top, right, bottom, radius)
  cairo_set_line_width(canvas.cr, 1)
  cairo_stroke(canvas.cr)

proc ellipsePath(cairoContext: pointer, centerX, centerY, radiusX, radiusY: float32) =
  cairo_save(cairoContext)
  cairo_translate(cairoContext, centerX, centerY)
  cairo_scale(cairoContext, max(radiusX, 0.01), max(radiusY, 0.01))
  cairo_new_sub_path(cairoContext)
  cairo_arc(cairoContext, 0, 0, 1, 0, 2 * PI)
  cairo_restore(cairoContext)   # the path keeps its shape; the line width below is in plain pixels

proc fillEllipse*(canvas: var CairoCanvas, centerX, centerY, radiusX, radiusY: float32, brush: Brush) =
  setColor(canvas, brush)
  ellipsePath(canvas.cr, centerX, centerY, radiusX, radiusY)
  cairo_fill(canvas.cr)

proc strokeEllipse*(canvas: var CairoCanvas, centerX, centerY, radiusX, radiusY: float32, brush: Brush, width: float32) =
  setColor(canvas, brush)
  ellipsePath(canvas.cr, centerX, centerY, radiusX, radiusY)
  cairo_set_line_width(canvas.cr, width)
  cairo_stroke(canvas.cr)

proc clipWindow*(canvas: var CairoCanvas, width, height, radius: float32) =
  ## Rounded window corners: everything outside stays transparent.
  roundedPath(canvas.cr, 0, 0, width, height, radius)
  cairo_clip(canvas.cr)

proc clearSurface*(canvas: var CairoCanvas, rgb: int, alpha: float32) =
  ## Translucent: the desktop shows through where a compositor exists (otherwise an opaque surface).
  cairo_set_operator(canvas.cr, CairoOperatorSource)
  cairo_set_source_rgba(canvas.cr, ((rgb shr 16) and 0xFF).float / 255, ((rgb shr 8) and 0xFF).float / 255,
                        (rgb and 0xFF).float / 255, if canvas.opaque: 1.0 else: alpha.float)
  cairo_paint(canvas.cr)
  cairo_set_operator(canvas.cr, CairoOperatorOver)

proc pushOpacity*(canvas: var CairoCanvas, alpha: float32) =
  ## Draws into a group until `popOpacity`, which blends the group onto the frame at `alpha`.
  cairo_push_group(canvas.cr)
  canvas.groupAlpha = alpha

proc popOpacity*(canvas: var CairoCanvas) =
  cairo_pop_group_to_source(canvas.cr)
  cairo_paint_with_alpha(canvas.cr, canvas.groupAlpha)

proc layoutFor(canvas: CairoCanvas, font: FontRole, text: string, width: float32): pointer =
  ## A Pango layout in the font role; wrapping fonts wrap at `width`, the others stay on one line.
  let spec = Fonts[font]
  result = pango_cairo_create_layout(canvas.cr)
  let description = pango_font_description_new()
  pango_font_description_set_family(description, FontFamily)
  pango_font_description_set_weight(description, if spec.bold: PangoWeightBold else: PangoWeightNormal)
  pango_font_description_set_absolute_size(description, spec.sizePx * PangoScale)
  pango_layout_set_font_description(result, description)
  pango_font_description_free(description)
  pango_layout_set_text(result, text.cstring, text.len.cint)
  if spec.wrap:
    pango_layout_set_width(result, cint(max(width, 1) * PangoScale))
    pango_layout_set_wrap(result, PangoWrapWordChar)

proc measureRaw*(canvas: var CairoCanvas, font: FontRole, text: string): float32 =
  let layout = layoutFor(canvas, font, text, 100000)
  var w, h: cint
  pango_layout_get_pixel_size(layout, addr w, addr h)
  g_object_unref(layout)
  w.float32

proc textHeightRaw*(canvas: var CairoCanvas, font: FontRole, text: string, width: float32): float32 =
  let layout = layoutFor(canvas, font, text, width)
  var w, h: cint
  pango_layout_get_pixel_size(layout, addr w, addr h)
  g_object_unref(layout)
  h.float32

proc drawTextRaw*(canvas: var CairoCanvas, font: FontRole, text: string, bounds: Box, brush: Brush) =
  ## Clipped to `bounds`. Single-line fonts are centred vertically in the box (like the Windows text formats),
  ## wrapping ones start at the top.
  let layout = layoutFor(canvas, font, text, bounds.w)
  var w, h: cint
  pango_layout_get_pixel_size(layout, addr w, addr h)
  cairo_save(canvas.cr)
  cairo_rectangle(canvas.cr, bounds.x, bounds.y, bounds.w, bounds.h)
  cairo_clip(canvas.cr)
  setColor(canvas, brush)
  let top = if Fonts[font].wrap: bounds.y else: bounds.y + (bounds.h - h.float32) / 2
  cairo_move_to(canvas.cr, bounds.x, top)
  pango_cairo_show_layout(canvas.cr, layout)
  cairo_restore(canvas.cr)
  g_object_unref(layout)

# ---------------------------------------------------------------- pictures

proc releaseImages*(canvas: var CairoCanvas) =
  for surface in canvas.images.values: cairo_surface_destroy(surface)
  canvas.images.clear()

proc drawImage*(canvas: var CairoCanvas, key: string, image: DecodedImage, x, y, width, height, radius: float32,
                border: Brush): bool =
  ## The picture covers the box, centred; the overflow is cropped by the rounded corners.
  if image.width <= 0 or image.pixels.len < image.width * image.height * 4: return false
  let cacheKey = key & "|" & $image.width & "x" & $image.height
  if not canvas.images.hasKey(cacheKey):
    if canvas.images.len >= MaxCairoImages: releaseImages(canvas)
    let surface = cairo_image_surface_create(CairoFormatArgb32, image.width, image.height)
    let data = cairo_image_surface_get_data(surface)
    let stride = cairo_image_surface_get_stride(surface)
    if data == nil: cairo_surface_destroy(surface); return false
    cairo_surface_flush(surface)
    for row in 0 ..< image.height:   # premultiplied BGRA is cairo's ARGB32 on little-endian machines
      copyMem(addr data[row * stride], unsafeAddr image.pixels[row * image.width * 4], image.width * 4)
    cairo_surface_mark_dirty(surface)
    canvas.images[cacheKey] = surface
  cairo_save(canvas.cr)
  roundedPath(canvas.cr, x, y, x + width, y + height, radius)
  cairo_clip(canvas.cr)
  cairo_set_source_surface(canvas.cr, canvas.images[cacheKey], x - (image.width.float32 - width) / 2, y - (image.height.float32 - height) / 2)
  cairo_paint(canvas.cr)
  cairo_restore(canvas.cr)
  strokeRoundedRect(canvas, x + 0.5, y + 0.5, x + width - 0.5, y + height - 0.5, radius, border)
  true

proc decodeImageFile*(path: string, boxWidth, boxHeight: int32): DecodedImage =
  ## Decodes the image file with GdkPixbuf and scales it (aspect kept) just far enough to cover boxWidth x boxHeight;
  ## the caller crops the overflow. width == 0 on any failure. Never raises.
  var error: pointer
  let loaded = gdk_pixbuf_new_from_file(path.cstring, addr error)
  if loaded == nil:
    if error != nil: g_free(error)
    return
  var pixbuf = loaded
  let oriented = gdk_pixbuf_apply_embedded_orientation(pixbuf)
  if oriented != nil:
    g_object_unref(pixbuf)
    pixbuf = oriented
  defer: g_object_unref(pixbuf)
  let sourceWidth = gdk_pixbuf_get_width(pixbuf)
  let sourceHeight = gdk_pixbuf_get_height(pixbuf)
  if sourceWidth <= 0 or sourceHeight <= 0: return
  let scale = max(boxWidth.float / sourceWidth.float, boxHeight.float / sourceHeight.float)
  let scaledWidth = max(int32(ceil(sourceWidth.float * scale)), boxWidth)
  let scaledHeight = max(int32(ceil(sourceHeight.float * scale)), boxHeight)
  let scaled = gdk_pixbuf_scale_simple(pixbuf, scaledWidth, scaledHeight, GdkInterpHyper)
  if scaled == nil: return
  defer: g_object_unref(scaled)
  let channels = gdk_pixbuf_get_n_channels(scaled)
  let stride = gdk_pixbuf_get_rowstride(scaled)
  let source = gdk_pixbuf_get_pixels(scaled)
  if source == nil or channels < 3: return
  var pixels = newSeq[byte](scaledWidth * scaledHeight * 4)
  for row in 0 ..< scaledHeight:
    for column in 0 ..< scaledWidth:
      let pixelOffset = row * stride + column * channels
      let alpha = if channels >= 4: source[pixelOffset + 3].int else: 255
      let target = (row * scaledWidth + column) * 4
      pixels[target] = byte((source[pixelOffset + 2].int * alpha + 127) div 255)       # B
      pixels[target + 1] = byte((source[pixelOffset + 1].int * alpha + 127) div 255)   # G
      pixels[target + 2] = byte((source[pixelOffset].int * alpha + 127) div 255)       # R
      pixels[target + 3] = byte(alpha)
  DecodedImage(width: scaledWidth, height: scaledHeight, pixels: pixels)
