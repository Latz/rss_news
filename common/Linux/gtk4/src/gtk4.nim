## Hand-written bindings for exactly the GTK 4 / GLib / Cairo / Pango / GdkPixbuf calls Newsboard uses. The C headers
## give the prototypes (so the declarations below only name the pieces we call); linking goes through pkg-config.
## Build requirements: libgtk-4-dev libcairo2-dev libpango1.0-dev libgdk-pixbuf-2.0-dev (see Linux/README.md).

{.passC: gorge("pkg-config --cflags gtk4").}
{.passL: gorge("pkg-config --libs gtk4").}

{.pragma: gtkc, importc, cdecl, header: "<gtk/gtk.h>".}
{.pragma: cairoc, importc, cdecl, header: "<cairo.h>".}
{.pragma: pangoc, importc, cdecl, header: "<pango/pangocairo.h>".}
{.pragma: pixbufc, importc, cdecl, header: "<gdk-pixbuf/gdk-pixbuf.h>".}

type
  gboolean* = cint
  GPointer* = pointer
  GtkWidget* = pointer
  GtkWindow* = pointer
  GCallbackProc* = proc () {.cdecl.}
  GSourceFunc* = proc (data: pointer): gboolean {.cdecl.}
  DrawFunc* = proc (area: pointer, cr: pointer, width, height: cint, data: pointer) {.cdecl.}
  GdkRectangle* {.importc: "GdkRectangle", header: "<gtk/gtk.h>", bycopy.} = object
    x*, y*, width*, height*: cint
  GdkRGBA* {.importc: "GdkRGBA", header: "<gtk/gtk.h>", bycopy.} = object
    red*, green*, blue*, alpha*: cfloat
  PangoRectangle* {.importc: "PangoRectangle", header: "<pango/pangocairo.h>", bycopy.} = object
    x*, y*, width*, height*: cint

const
  FalseC* = 0.cint
  TrueC* = 1.cint
  PangoScale* = 1024
  GtkOrientationHorizontal* = 0.cint
  GtkOrientationVertical* = 1.cint
  GtkAlignFill* = 0.cint
  GtkAlignStart* = 1.cint
  GtkAlignEnd* = 2.cint
  GtkAlignCenter* = 3.cint
  GdkSurfaceEdgeNorthWest* = 0.cint
  GdkSurfaceEdgeNorth* = 1.cint
  GdkSurfaceEdgeNorthEast* = 2.cint
  GdkSurfaceEdgeWest* = 3.cint
  GdkSurfaceEdgeEast* = 4.cint
  GdkSurfaceEdgeSouthWest* = 5.cint
  GdkSurfaceEdgeSouth* = 6.cint
  GdkSurfaceEdgeSouthEast* = 7.cint
  GtkStyleProviderPriorityApplication* = 600.cuint
  CairoFormatArgb32* = 0.cint
  CairoOperatorClear* = 0.cint
  CairoOperatorSource* = 1.cint
  CairoOperatorOver* = 2.cint
  PangoWeightNormal* = 400.cint
  PangoWeightBold* = 700.cint
  PangoWrapWordChar* = 2.cint
  GdkInterpBilinear* = 2.cint
  GdkInterpHyper* = 3.cint
  GtkInterfaceColorSchemeDark* = 2.cint
  GtkPositionBottom* = 3.cint

# ---------------------------------------------------------------- GLib / GObject
proc g_idle_add*(function: GSourceFunc, data: pointer): cuint {.gtkc.}
proc g_timeout_add*(interval: cuint, function: GSourceFunc, data: pointer): cuint {.gtkc.}
proc g_source_remove*(tag: cuint): gboolean {.gtkc.}
proc g_main_context_iteration*(context: pointer, mayBlock: gboolean): gboolean {.gtkc.}
proc g_main_context_pending*(context: pointer): gboolean {.gtkc.}
proc g_signal_connect_data*(instance: pointer, detailedSignal: cstring, handler: pointer, data: pointer,
                            destroyData: pointer, flags: cint): culong {.gtkc.}
proc g_object_unref*(obj: pointer) {.gtkc.}
proc g_object_get*(obj: pointer, firstProperty: cstring) {.gtkc, varargs.}
proc g_object_set*(obj: pointer, firstProperty: cstring) {.gtkc, varargs.}
proc g_set_prgname*(name: cstring) {.gtkc.}
proc g_set_application_name*(name: cstring) {.gtkc.}
proc g_free*(mem: pointer) {.gtkc.}
proc g_app_info_launch_default_for_uri*(uri: cstring, context: pointer, error: pointer): gboolean {.gtkc.}

template connect*(instance: pointer, signal: cstring, handler: untyped, data: pointer = nil) =
  discard g_signal_connect_data(instance, signal, cast[pointer](handler), data, nil, 0)

# GSettings (org.gnome.desktop.interface color-scheme: the freedesktop "prefer dark" choice, also on XFCE/KDE)
proc g_settings_schema_source_get_default*(): pointer {.gtkc.}
proc g_settings_schema_source_lookup*(source: pointer, schemaId: cstring, recursive: gboolean): pointer {.gtkc.}
proc g_settings_schema_unref*(schema: pointer) {.gtkc.}
proc g_settings_new*(schemaId: cstring): pointer {.gtkc.}
proc g_settings_get_string*(settings: pointer, key: cstring): cstring {.gtkc.}

# ---------------------------------------------------------------- GDK
proc gdk_display_get_default*(): pointer {.gtkc.}
proc gdk_toplevel_begin_move*(toplevel: pointer, device: pointer, button: cint, x, y: cdouble, timestamp: uint32) {.gtkc.}
proc gdk_toplevel_begin_resize*(toplevel: pointer, edge: cint, device: pointer, button: cint, x, y: cdouble, timestamp: uint32) {.gtkc.}
proc gdk_rgba_parse*(rgba: ptr GdkRGBA, spec: cstring): gboolean {.gtkc.}
proc gdk_display_is_composited*(display: pointer): gboolean {.gtkc.}

# ---------------------------------------------------------------- GTK: init, widgets
proc gtk_init*() {.gtkc.}
proc gtk_window_new*(): GtkWidget {.gtkc.}
proc gtk_window_set_title*(window: GtkWidget, title: cstring) {.gtkc.}
proc gtk_window_set_default_size*(window: GtkWidget, width, height: cint) {.gtkc.}
proc gtk_window_get_default_size*(window: GtkWidget, width, height: ptr cint) {.gtkc.}
proc gtk_window_set_decorated*(window: GtkWidget, setting: gboolean) {.gtkc.}
proc gtk_window_set_child*(window: GtkWidget, child: GtkWidget) {.gtkc.}
proc gtk_window_present*(window: GtkWidget) {.gtkc.}
proc gtk_window_destroy*(window: GtkWidget) {.gtkc.}
proc gtk_window_close*(window: GtkWidget) {.gtkc.}
proc gtk_window_set_icon_name*(window: GtkWidget, name: cstring) {.gtkc.}
proc gtk_window_set_transient_for*(window: GtkWidget, parent: GtkWidget) {.gtkc.}
proc gtk_window_set_modal*(window: GtkWidget, modal: gboolean) {.gtkc.}
proc gtk_window_set_resizable*(window: GtkWidget, resizable: gboolean) {.gtkc.}
proc gtk_window_set_default_widget*(window: GtkWidget, widget: GtkWidget) {.gtkc.}
proc gtk_window_get_titlebar*(window: GtkWidget): GtkWidget {.gtkc.}
proc gtk_widget_set_visible*(widget: GtkWidget, visible: gboolean) {.gtkc.}
proc gtk_widget_get_width*(widget: GtkWidget): cint {.gtkc.}
proc gtk_widget_get_height*(widget: GtkWidget): cint {.gtkc.}
proc gtk_widget_queue_draw*(widget: GtkWidget) {.gtkc.}
proc gtk_widget_set_size_request*(widget: GtkWidget, width, height: cint) {.gtkc.}
proc gtk_widget_add_css_class*(widget: GtkWidget, name: cstring) {.gtkc.}
proc gtk_widget_add_controller*(widget: GtkWidget, controller: pointer) {.gtkc.}
proc gtk_widget_set_cursor_from_name*(widget: GtkWidget, name: cstring) {.gtkc.}
proc gtk_widget_get_native*(widget: GtkWidget): pointer {.gtkc.}
proc gtk_widget_set_parent*(widget: GtkWidget, parent: GtkWidget) {.gtkc.}
proc gtk_widget_unparent*(widget: GtkWidget) {.gtkc.}
proc gtk_widget_set_hexpand*(widget: GtkWidget, expand: gboolean) {.gtkc.}
proc gtk_widget_set_vexpand*(widget: GtkWidget, expand: gboolean) {.gtkc.}
proc gtk_widget_set_halign*(widget: GtkWidget, align: cint) {.gtkc.}
proc gtk_widget_set_valign*(widget: GtkWidget, align: cint) {.gtkc.}
proc gtk_widget_set_margin_start*(widget: GtkWidget, margin: cint) {.gtkc.}
proc gtk_widget_set_margin_end*(widget: GtkWidget, margin: cint) {.gtkc.}
proc gtk_widget_set_margin_top*(widget: GtkWidget, margin: cint) {.gtkc.}
proc gtk_widget_set_margin_bottom*(widget: GtkWidget, margin: cint) {.gtkc.}
proc gtk_widget_set_sensitive*(widget: GtkWidget, sensitive: gboolean) {.gtkc.}
proc gtk_widget_set_tooltip_text*(widget: GtkWidget, text: cstring) {.gtkc.}
proc gtk_widget_grab_focus*(widget: GtkWidget): gboolean {.gtkc.}
proc gtk_native_get_surface*(native: pointer): pointer {.gtkc.}
proc gtk_drawing_area_new*(): GtkWidget {.gtkc.}
proc gtk_drawing_area_set_draw_func*(area: GtkWidget, drawFunc: pointer, data: pointer, destroy: pointer) {.gtkc.}
proc gtk_css_provider_new*(): pointer {.gtkc.}
proc gtk_css_provider_load_from_string*(provider: pointer, text: cstring) {.gtkc.}
proc gtk_style_context_add_provider_for_display*(display: pointer, provider: pointer, priority: cuint) {.gtkc.}
proc gtk_settings_get_default*(): pointer {.gtkc.}
proc gtk_show_uri*(parent: GtkWidget, uri: cstring, timestamp: uint32) {.gtkc.}

# controllers
proc gtk_gesture_click_new*(): pointer {.gtkc.}
proc gtk_gesture_single_set_button*(gesture: pointer, button: cuint) {.gtkc.}
proc gtk_gesture_single_get_current_button*(gesture: pointer): cuint {.gtkc.}
proc gtk_event_controller_motion_new*(): pointer {.gtkc.}
proc gtk_event_controller_get_current_event_device*(controller: pointer): pointer {.gtkc.}
proc gtk_event_controller_get_current_event_time*(controller: pointer): uint32 {.gtkc.}
proc gtk_event_controller_key_new*(): pointer {.gtkc.}

# popover
proc gtk_popover_new*(): GtkWidget {.gtkc.}
proc gtk_popover_set_child*(popover: GtkWidget, child: GtkWidget) {.gtkc.}
proc gtk_popover_set_pointing_to*(popover: GtkWidget, rect: ptr GdkRectangle) {.gtkc.}
proc gtk_popover_set_has_arrow*(popover: GtkWidget, hasArrow: gboolean) {.gtkc.}
proc gtk_popover_popup*(popover: GtkWidget) {.gtkc.}
proc gtk_popover_popdown*(popover: GtkWidget) {.gtkc.}
proc gtk_popover_set_position*(popover: GtkWidget, position: cint) {.gtkc.}

# layout and input widgets
proc gtk_box_new*(orientation: cint, spacing: cint): GtkWidget {.gtkc.}
proc gtk_box_append*(box: GtkWidget, child: GtkWidget) {.gtkc.}
proc gtk_box_remove*(box: GtkWidget, child: GtkWidget) {.gtkc.}
proc gtk_widget_get_first_child*(widget: GtkWidget): GtkWidget {.gtkc.}
proc gtk_widget_get_next_sibling*(widget: GtkWidget): GtkWidget {.gtkc.}
proc gtk_grid_new*(): GtkWidget {.gtkc.}
proc gtk_grid_attach*(grid: GtkWidget, child: GtkWidget, column, row, width, height: cint) {.gtkc.}
proc gtk_grid_set_row_spacing*(grid: GtkWidget, spacing: cuint) {.gtkc.}
proc gtk_grid_set_column_spacing*(grid: GtkWidget, spacing: cuint) {.gtkc.}
proc gtk_label_new*(text: cstring): GtkWidget {.gtkc.}
proc gtk_label_set_text*(label: GtkWidget, text: cstring) {.gtkc.}
proc gtk_label_set_wrap*(label: GtkWidget, wrap: gboolean) {.gtkc.}
proc gtk_label_set_xalign*(label: GtkWidget, xalign: cfloat) {.gtkc.}
proc gtk_label_set_selectable*(label: GtkWidget, selectable: gboolean) {.gtkc.}
proc gtk_label_set_max_width_chars*(label: GtkWidget, n: cint) {.gtkc.}
proc gtk_button_new_with_label*(label: cstring): GtkWidget {.gtkc.}
proc gtk_button_set_label*(button: GtkWidget, label: cstring) {.gtkc.}
proc gtk_entry_new*(): GtkWidget {.gtkc.}
proc gtk_entry_set_visibility*(entry: GtkWidget, visible: gboolean) {.gtkc.}
proc gtk_entry_set_placeholder_text*(entry: GtkWidget, text: cstring) {.gtkc.}
proc gtk_editable_get_text*(editable: GtkWidget): cstring {.gtkc.}
proc gtk_editable_set_text*(editable: GtkWidget, text: cstring) {.gtkc.}
proc gtk_check_button_new_with_label*(label: cstring): GtkWidget {.gtkc.}
proc gtk_check_button_get_active*(button: GtkWidget): gboolean {.gtkc.}
proc gtk_check_button_set_active*(button: GtkWidget, setting: gboolean) {.gtkc.}
proc gtk_check_button_set_group*(button: GtkWidget, group: GtkWidget) {.gtkc.}
proc gtk_spin_button_new_with_range*(minValue, maxValue, step: cdouble): GtkWidget {.gtkc.}
proc gtk_spin_button_get_value_as_int*(spin: GtkWidget): cint {.gtkc.}
proc gtk_spin_button_set_value*(spin: GtkWidget, value: cdouble) {.gtkc.}
proc gtk_scale_new_with_range*(orientation: cint, minValue, maxValue, step: cdouble): GtkWidget {.gtkc.}
proc gtk_scale_set_draw_value*(scale: GtkWidget, drawValue: gboolean) {.gtkc.}
proc gtk_range_get_value*(range: GtkWidget): cdouble {.gtkc.}
proc gtk_range_set_value*(range: GtkWidget, value: cdouble) {.gtkc.}
proc gtk_drop_down_new_from_strings*(strings: pointer): GtkWidget {.gtkc.}
proc gtk_drop_down_get_selected*(dropDown: GtkWidget): cuint {.gtkc.}
proc gtk_drop_down_set_selected*(dropDown: GtkWidget, position: cuint) {.gtkc.}
proc gtk_text_view_new*(): GtkWidget {.gtkc.}
proc gtk_text_view_get_buffer*(textView: GtkWidget): pointer {.gtkc.}
proc gtk_text_view_set_wrap_mode*(textView: GtkWidget, mode: cint) {.gtkc.}
proc gtk_text_view_set_editable*(textView: GtkWidget, setting: gboolean) {.gtkc.}
proc gtk_text_view_set_monospace*(textView: GtkWidget, monospace: gboolean) {.gtkc.}
proc gtk_text_buffer_set_text*(buffer: pointer, text: cstring, len: cint) {.gtkc.}
proc gtk_text_buffer_get_start_iter*(buffer: pointer, iter: pointer) {.gtkc.}
proc gtk_text_buffer_get_end_iter*(buffer: pointer, iter: pointer) {.gtkc.}
proc gtk_text_buffer_get_text*(buffer: pointer, start, finish: pointer, includeHidden: gboolean): cstring {.gtkc.}
proc gtk_scrolled_window_new*(): GtkWidget {.gtkc.}
proc gtk_scrolled_window_set_child*(window: GtkWidget, child: GtkWidget) {.gtkc.}
proc gtk_scrolled_window_set_min_content_height*(window: GtkWidget, height: cint) {.gtkc.}
proc gtk_scrolled_window_set_policy*(window: GtkWidget, horizontal, vertical: cint) {.gtkc.}
proc gtk_notebook_new*(): GtkWidget {.gtkc.}
proc gtk_notebook_append_page*(notebook: GtkWidget, child: GtkWidget, tabLabel: GtkWidget): cint {.gtkc.}
proc gtk_separator_new*(orientation: cint): GtkWidget {.gtkc.}
proc gtk_frame_new*(label: cstring): GtkWidget {.gtkc.}
proc gtk_frame_set_child*(frame: GtkWidget, child: GtkWidget) {.gtkc.}

# ---------------------------------------------------------------- Cairo
proc cairo_save*(cairoContext: pointer) {.cairoc.}
proc cairo_restore*(cairoContext: pointer) {.cairoc.}
proc cairo_new_path*(cairoContext: pointer) {.cairoc.}
proc cairo_new_sub_path*(cairoContext: pointer) {.cairoc.}
proc cairo_close_path*(cairoContext: pointer) {.cairoc.}
proc cairo_arc*(cairoContext: pointer, centerX, centerY, radius, angle1, angle2: cdouble) {.cairoc.}
proc cairo_rectangle*(cairoContext: pointer, x, y, width, height: cdouble) {.cairoc.}
proc cairo_move_to*(cairoContext: pointer, x, y: cdouble) {.cairoc.}
proc cairo_translate*(cairoContext: pointer, translateX, translateY: cdouble) {.cairoc.}
proc cairo_scale*(cairoContext: pointer, scaleX, scaleY: cdouble) {.cairoc.}
proc cairo_fill*(cairoContext: pointer) {.cairoc.}
proc cairo_stroke*(cairoContext: pointer) {.cairoc.}
proc cairo_clip*(cairoContext: pointer) {.cairoc.}
proc cairo_paint*(cairoContext: pointer) {.cairoc.}
proc cairo_paint_with_alpha*(cairoContext: pointer, alpha: cdouble) {.cairoc.}
proc cairo_push_group*(cairoContext: pointer) {.cairoc.}
proc cairo_pop_group_to_source*(cairoContext: pointer) {.cairoc.}
proc cairo_set_source_rgba*(cairoContext: pointer, red, green, blue, alpha: cdouble) {.cairoc.}
proc cairo_set_line_width*(cairoContext: pointer, width: cdouble) {.cairoc.}
proc cairo_set_operator*(cairoContext: pointer, operation: cint) {.cairoc.}
proc cairo_set_source_surface*(cairoContext: pointer, surface: pointer, x, y: cdouble) {.cairoc.}
proc cairo_image_surface_create*(format: cint, width, height: cint): pointer {.cairoc.}
proc cairo_image_surface_get_data*(surface: pointer): ptr UncheckedArray[byte] {.cairoc.}
proc cairo_image_surface_get_stride*(surface: pointer): cint {.cairoc.}
proc cairo_surface_flush*(surface: pointer) {.cairoc.}
proc cairo_surface_mark_dirty*(surface: pointer) {.cairoc.}
proc cairo_surface_destroy*(surface: pointer) {.cairoc.}
proc cairo_create*(target: pointer): pointer {.cairoc.}
proc cairo_destroy*(cairoContext: pointer) {.cairoc.}

# ---------------------------------------------------------------- Pango
proc pango_cairo_create_layout*(cairoContext: pointer): pointer {.pangoc.}
proc pango_cairo_show_layout*(cairoContext: pointer, layout: pointer) {.pangoc.}
proc pango_layout_set_text*(layout: pointer, text: cstring, length: cint) {.pangoc.}
proc pango_layout_set_font_description*(layout: pointer, desc: pointer) {.pangoc.}
proc pango_layout_set_width*(layout: pointer, width: cint) {.pangoc.}
proc pango_layout_set_wrap*(layout: pointer, wrap: cint) {.pangoc.}
proc pango_layout_get_pixel_size*(layout: pointer, width, height: ptr cint) {.pangoc.}
proc pango_font_description_new*(): pointer {.pangoc.}
proc pango_font_description_free*(desc: pointer) {.pangoc.}
proc pango_font_description_set_family*(desc: pointer, family: cstring) {.pangoc.}
proc pango_font_description_set_weight*(desc: pointer, weight: cint) {.pangoc.}
proc pango_font_description_set_absolute_size*(desc: pointer, size: cdouble) {.pangoc.}

# ---------------------------------------------------------------- GdkPixbuf
proc gdk_pixbuf_new_from_file*(filename: cstring, error: pointer): pointer {.pixbufc.}
proc gdk_pixbuf_get_width*(pixbuf: pointer): cint {.pixbufc.}
proc gdk_pixbuf_get_height*(pixbuf: pointer): cint {.pixbufc.}
proc gdk_pixbuf_get_n_channels*(pixbuf: pointer): cint {.pixbufc.}
proc gdk_pixbuf_get_rowstride*(pixbuf: pointer): cint {.pixbufc.}
proc gdk_pixbuf_get_pixels*(pixbuf: pointer): ptr UncheckedArray[byte] {.pixbufc.}
proc gdk_pixbuf_scale_simple*(src: pointer, destWidth, destHeight: cint, interpType: cint): pointer {.pixbufc.}
proc gdk_pixbuf_apply_embedded_orientation*(src: pointer): pointer {.pixbufc.}
