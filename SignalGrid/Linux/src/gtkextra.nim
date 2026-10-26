## GTK 4 / Pango / Cairo calls SignalGrid needs on top of the shared bindings in common/Linux/gtk4 (gtk4.nim).
import gtk4

{.pragma: gtkc, importc, cdecl, header: "<gtk/gtk.h>".}
{.pragma: pangoc, importc, cdecl, header: "<pango/pangocairo.h>".}

const
  GdkShiftMask* = 1'u32
  GdkControlMask* = 4'u32
  GdkAltMask* = 8'u32
  GtkScrollVertical* = 1.cuint
  GtkScrollDiscrete* = 16.cuint

proc gdk_keyval_to_unicode*(keyval: cuint): uint32 {.gtkc.}
proc gtk_event_controller_get_current_event_state*(controller: pointer): cuint {.gtkc.}
proc gtk_event_controller_scroll_new*(flags: cuint): pointer {.gtkc.}
proc gtk_event_controller_set_propagation_phase*(controller: pointer, phase: cint) {.gtkc.}
proc gtk_widget_set_focusable*(widget: pointer, focusable: gboolean) {.gtkc.}
proc gtk_widget_get_clipboard*(widget: pointer): pointer {.gtkc.}
proc gdk_clipboard_set_text*(clipboard: pointer, text: cstring) {.gtkc.}
proc gtk_widget_get_scale_factor*(widget: pointer): cint {.gtkc.}

# Pango: font map / context without a cairo context, family list, extents
proc pango_cairo_font_map_get_default*(): pointer {.pangoc.}
proc pango_font_map_create_context*(map: pointer): pointer {.pangoc.}
proc pango_font_map_list_families*(map: pointer, families: pointer, n: ptr cint) {.pangoc.}
proc pango_font_family_get_name*(family: pointer): cstring {.pangoc.}
proc pango_layout_new*(context: pointer): pointer {.pangoc.}
proc pango_cairo_update_layout*(cairoContext: pointer, layout: pointer) {.pangoc.}
proc pango_layout_get_extents*(layout: pointer, ink, logical: ptr PangoRectangle) {.pangoc.}
proc pango_font_description_set_style*(desc: pointer, style: cint) {.pangoc.}
