## The settings window: intervals, feeddaemon, theme and the feed list (one "Name | URL" per line, as in feeds.txt).
import std/strutils
import gtk4
import settings

type SaveHandler* = proc (s: Settings, feedsText: string, daemonNever: bool) {.nimcall.}

var
  dlg, rotate, refresh, daemonCheck, themeDrop, feedsView: pointer
  handler: SaveHandler

proc closeDialog() =
  if dlg != nil:
    let dialog = dlg
    dlg = nil
    gtk_window_destroy(dialog)

proc closeRequested(w: pointer, data: pointer): gboolean {.cdecl.} =
  discard w; discard data
  dlg = nil
  FalseC

proc cancelClicked(button: pointer, data: pointer) {.cdecl.} =
  discard button; discard data
  closeDialog()

proc saveClicked(button: pointer, data: pointer) {.cdecl.} =
  discard data
  var settings = Settings(rotateSec: gtk_spin_button_get_value_as_int(rotate).int,
                   refreshMin: gtk_spin_button_get_value_as_int(refresh).int,
                   theme: ThemeMode(gtk_drop_down_get_selected(themeDrop).int))
  var start, z: array[16, pointer]    # GtkTextIter (80 bytes)
  let buffer = gtk_text_view_get_buffer(feedsView)
  gtk_text_buffer_get_start_iter(buffer, addr start)
  gtk_text_buffer_get_end_iter(buffer, addr z)
  let text = gtk_text_buffer_get_text(buffer, addr start, addr z, FalseC)
  let feedsText = if text != nil: $text else: ""
  if text != nil: g_free(text)
  let never = gtk_check_button_get_active(daemonCheck) == 0
  if handler != nil: handler(settings.clamped, feedsText, never)
  closeDialog()

proc label(text: string): pointer =
  result = gtk_label_new(text.cstring)
  gtk_label_set_xalign(result, 0)

proc openSettings*(parent: pointer, cur: Settings, feedsText: string, daemonNever: bool, onSave: SaveHandler) =
  if dlg != nil:
    gtk_window_present(dlg)
    return
  handler = onSave
  dlg = gtk_window_new()
  gtk_window_set_title(dlg, "GlanceNews – Settings")
  gtk_window_set_icon_name(dlg, "de.latz.glancenews")
  gtk_window_set_default_size(dlg, 520, 480)
  if parent != nil: gtk_window_set_transient_for(dlg, parent)

  let grid = gtk_grid_new()
  gtk_grid_set_row_spacing(grid, 10)
  gtk_grid_set_column_spacing(grid, 12)
  rotate = gtk_spin_button_new_with_range(MinRotateSec.cdouble, MaxRotateSec.cdouble, 1)
  gtk_spin_button_set_value(rotate, cur.rotateSec.cdouble)
  refresh = gtk_spin_button_new_with_range(MinRefreshMin.cdouble, MaxRefreshMin.cdouble, 1)
  gtk_spin_button_set_value(refresh, cur.refreshMin.cdouble)
  daemonCheck = gtk_check_button_new_with_label("Use the feeddaemon when it runs")
  gtk_check_button_set_active(daemonCheck, if daemonNever: FalseC else: TrueC)
  var themes = [cstring "System", "Dark", "Light", nil]
  themeDrop = gtk_drop_down_new_from_strings(addr themes[0])
  gtk_drop_down_set_selected(themeDrop, ord(cur.theme).cuint)
  gtk_grid_attach(grid, label("Headline changes every (seconds)"), 0, 0, 1, 1)
  gtk_grid_attach(grid, rotate, 1, 0, 1, 1)
  gtk_grid_attach(grid, label("Fetch feeds every (minutes)"), 0, 1, 1, 1)
  gtk_grid_attach(grid, refresh, 1, 1, 1, 1)
  gtk_grid_attach(grid, label("Theme"), 0, 2, 1, 1)
  gtk_grid_attach(grid, themeDrop, 1, 2, 1, 1)
  gtk_grid_attach(grid, daemonCheck, 0, 3, 2, 1)

  feedsView = gtk_text_view_new()
  gtk_text_view_set_monospace(feedsView, TrueC)
  gtk_text_view_set_wrap_mode(feedsView, 0)
  gtk_text_buffer_set_text(gtk_text_view_get_buffer(feedsView), feedsText.cstring, feedsText.len.cint)
  let scroll = gtk_scrolled_window_new()
  gtk_scrolled_window_set_child(scroll, feedsView)
  gtk_scrolled_window_set_min_content_height(scroll, 180)
  gtk_widget_set_vexpand(scroll, TrueC)

  let save = gtk_button_new_with_label("Save")
  gtk_widget_add_css_class(save, "suggested-action")
  let cancel = gtk_button_new_with_label("Cancel")
  connect(save, "clicked", saveClicked)
  connect(cancel, "clicked", cancelClicked)
  let buttons = gtk_box_new(GtkOrientationHorizontal, 8)
  gtk_widget_set_halign(buttons, GtkAlignEnd)
  gtk_box_append(buttons, cancel)
  gtk_box_append(buttons, save)

  let box = gtk_box_new(GtkOrientationVertical, 12)
  gtk_widget_set_margin_start(box, 16)
  gtk_widget_set_margin_end(box, 16)
  gtk_widget_set_margin_top(box, 16)
  gtk_widget_set_margin_bottom(box, 16)
  gtk_box_append(box, grid)
  gtk_box_append(box, label("Feeds (one per line: Name | URL)"))
  gtk_box_append(box, scroll)
  gtk_box_append(box, buttons)
  gtk_window_set_child(dlg, box)
  connect(dlg, "close-request", closeRequested)
  gtk_window_present(dlg)
