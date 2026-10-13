## The few Pango layout calls GlanceNews needs on top of common/Linux/gtk4 (ellipsis + box height + alignment).
import gtk4

{.pragma: pangoc, importc, cdecl, header: "<pango/pangocairo.h>".}

const
  PangoEllipsizeEnd* = 3.cint
  PangoAlignLeft* = 0.cint
  PangoAlignCenter* = 1.cint

proc pango_layout_set_ellipsize*(layout: pointer, mode: cint) {.pangoc.}
proc pango_layout_set_height*(layout: pointer, height: cint) {.pangoc.}
proc pango_layout_set_alignment*(layout: pointer, alignment: cint) {.pangoc.}
