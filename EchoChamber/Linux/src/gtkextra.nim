## GTK 4 / Pango / Cairo calls EchoChamber needs on top of the shared bindings in common/Linux/gtk4 (gtk4.nim).
import gtk4

{.pragma: gtkc, importc, cdecl, header: "<gtk/gtk.h>".}
{.pragma: pangoc, importc, cdecl, header: "<pango/pangocairo.h>".}
{.pragma: cairoc, importc, cdecl, header: "<cairo.h>".}

const
  GdkShiftMask* = 1'u32
  GdkControlMask* = 4'u32
  GtkScrollBothAxes* = 3.cuint
  PangoAlignLeft* = 0.cint
  PangoAlignCenter* = 1.cint
  PangoAlignRight* = 2.cint
  PangoEllipsizeEnd* = 3.cint

proc gdk_keyval_to_unicode*(keyval: cuint): uint32 {.gtkc.}
proc gtk_event_controller_get_current_event_state*(controller: pointer): cuint {.gtkc.}
proc gtk_event_controller_scroll_new*(flags: cuint): pointer {.gtkc.}
proc gtk_widget_get_clipboard*(widget: pointer): pointer {.gtkc.}
proc gdk_clipboard_read_text_async*(clipboard, cancellable: pointer, callback: pointer, data: pointer) {.gtkc.}
proc gdk_clipboard_read_text_finish*(clipboard, res: pointer, error: pointer): cstring {.gtkc.}
proc gtk_widget_add_tick_callback*(widget: pointer, callback: pointer, data: pointer, notify: pointer): cuint {.gtkc.}
proc gtk_widget_remove_tick_callback*(widget: pointer, id: cuint) {.gtkc.}

# Pango: family list, layouts without a draw call
proc pango_cairo_font_map_get_default*(): pointer {.pangoc.}
proc pango_font_map_create_context*(map: pointer): pointer {.pangoc.}
proc pango_font_map_list_families*(map: pointer, families: pointer, n: ptr cint) {.pangoc.}
proc pango_font_family_get_name*(family: pointer): cstring {.pangoc.}
proc pango_layout_new*(context: pointer): pointer {.pangoc.}
proc pango_cairo_update_layout*(cairoContext: pointer, layout: pointer) {.pangoc.}
proc pango_layout_set_alignment*(layout: pointer, alignment: cint) {.pangoc.}
proc pango_layout_set_ellipsize*(layout: pointer, mode: cint) {.pangoc.}
proc pango_layout_set_height*(layout: pointer, height: cint) {.pangoc.}
proc pango_layout_set_single_paragraph_mode*(layout: pointer, setting: gboolean) {.pangoc.}

proc cairo_line_to*(cairoContext: pointer, x, y: cdouble) {.cairoc.}
const
  GdkAltMask* = 8'u32
  GtkScrollVertical* = 1.cuint

# settings window
proc gtk_string_list_new*(strings: pointer): pointer {.gtkc.}
proc gtk_drop_down_set_model*(dropDown: pointer, model: pointer) {.gtkc.}
proc gtk_notebook_set_current_page*(notebook: pointer, page: cint) {.gtkc.}
proc gtk_widget_remove_css_class*(widget: pointer, name: cstring) {.gtkc.}
