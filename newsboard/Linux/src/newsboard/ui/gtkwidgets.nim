## Small GTK 4 widget helpers shared by the Linux settings windows (labels, entries, spin buttons, a two-column form,
## modal windows, a button footer). Button callbacks are kept in `gActions`; the signal's data pointer is the index.

import gtk4

const Pad* = 12.cint

# ---------------------------------------------------------------- small widget helpers

var gActions*: seq[proc ()]   ## closures behind button clicks and the like; the signal's data pointer is the index

proc actionCallback*(widget: pointer, data: pointer) {.cdecl.} =
  discard widget
  gActions[cast[int](data)]()

proc onActivate*(widget: pointer, signal: cstring, action: proc ()) =
  gActions.add action
  discard g_signal_connect_data(widget, signal, cast[pointer](actionCallback), cast[pointer](gActions.high), nil, 0)

proc onClicked*(widget: pointer, action: proc ()) = onActivate(widget, "clicked", action)
proc onToggled*(widget: pointer, action: proc ()) = onActivate(widget, "toggled", action)

proc margins*(widget: pointer, all: cint) =
  gtk_widget_set_margin_start(widget, all); gtk_widget_set_margin_end(widget, all)
  gtk_widget_set_margin_top(widget, all); gtk_widget_set_margin_bottom(widget, all)

proc vbox*(spacing: cint = 8): pointer = gtk_box_new(GtkOrientationVertical, spacing)
proc hbox*(spacing: cint = 8): pointer = gtk_box_new(GtkOrientationHorizontal, spacing)

proc newLabel*(text: string, wrap = false): pointer =
  result = gtk_label_new(text.cstring)
  gtk_label_set_xalign(result, 0)
  if wrap:
    gtk_label_set_wrap(result, TrueC)
    gtk_label_set_max_width_chars(result, 60)

proc newHelp*(text: string): pointer =
  ## A small dimmed explanation under a field.
  result = newLabel(text, wrap = true)
  gtk_widget_add_css_class(result, "dim-label")
  gtk_widget_add_css_class(result, "caption")

proc newHeading*(text: string): pointer =
  result = newLabel(text)
  gtk_widget_add_css_class(result, "heading")

proc newEntry*(text: string, password = false): pointer =
  result = gtk_entry_new()
  gtk_editable_set_text(result, text.cstring)
  if password: gtk_entry_set_visibility(result, FalseC)
  gtk_widget_set_hexpand(result, TrueC)

proc textOf*(entry: pointer): string = $gtk_editable_get_text(entry)

proc newCheck*(text: string, active: bool): pointer =
  result = gtk_check_button_new_with_label(text.cstring)
  gtk_check_button_set_active(result, if active: TrueC else: FalseC)

proc isActive*(check: pointer): bool = gtk_check_button_get_active(check) != 0

proc newSpin*(low, high, value: int): pointer =
  result = gtk_spin_button_new_with_range(low.cdouble, high.cdouble, 1)
  gtk_spin_button_set_value(result, value.cdouble)

proc spinValue*(spin: pointer): int = gtk_spin_button_get_value_as_int(spin).int

proc newDropDown*(items: openArray[string], selected: int): pointer =
  let strings = allocCStringArray(@items)
  result = gtk_drop_down_new_from_strings(cast[pointer](strings))
  deallocCStringArray(strings)
  gtk_drop_down_set_selected(result, if selected < 0: 0xFFFFFFFF'u32 else: selected.cuint)   # GTK_INVALID_LIST_POSITION

proc selectedOf*(dropDown: pointer): int = gtk_drop_down_get_selected(dropDown).int

type MultiLine* = object
  scroller*, view*: pointer

proc newMultiLine*(text: string, height: cint): MultiLine =
  result.view = gtk_text_view_new()
  gtk_text_view_set_wrap_mode(result.view, 2)   # GTK_WRAP_WORD_CHAR
  gtk_text_buffer_set_text(gtk_text_view_get_buffer(result.view), text.cstring, -1)
  result.scroller = gtk_scrolled_window_new()
  gtk_scrolled_window_set_child(result.scroller, result.view)
  gtk_scrolled_window_set_min_content_height(result.scroller, height)
  gtk_widget_set_hexpand(result.scroller, TrueC)

proc textOf*(area: MultiLine): string =
  var startIter, endIter: array[16, pointer]   # GtkTextIter is an opaque 80-byte struct
  let buffer = gtk_text_view_get_buffer(area.view)
  gtk_text_buffer_get_start_iter(buffer, addr startIter)
  gtk_text_buffer_get_end_iter(buffer, addr endIter)
  let raw = gtk_text_buffer_get_text(buffer, addr startIter, addr endIter, FalseC)
  result = $raw
  g_free(raw)

type Form* = object
  grid*: pointer
  rows*: cint

proc newForm*(): Form =
  result.grid = gtk_grid_new()
  gtk_grid_set_row_spacing(result.grid, 8)
  gtk_grid_set_column_spacing(result.grid, 12)
  margins(result.grid, Pad)

proc addRow*(form: var Form, caption: string, field: pointer, hint = "") =
  ## "Caption | field" and, under the field, an optional dimmed hint.
  let captionLabel = newLabel(caption)
  gtk_widget_set_valign(captionLabel, GtkAlignStart)
  gtk_grid_attach(form.grid, captionLabel, 0, form.rows, 1, 1)
  gtk_grid_attach(form.grid, field, 1, form.rows, 1, 1)
  inc form.rows
  if hint.len > 0:
    gtk_grid_attach(form.grid, newHelp(hint), 1, form.rows, 1, 1)
    inc form.rows

proc addWide*(form: var Form, widget: pointer) =
  gtk_grid_attach(form.grid, widget, 0, form.rows, 2, 1)
  inc form.rows

proc newWindow*(title: string, width, height: cint, parent: pointer, modal: bool): pointer =
  result = gtk_window_new()
  gtk_window_set_title(result, title.cstring)
  gtk_window_set_default_size(result, width, height)
  if parent != nil:
    gtk_window_set_transient_for(result, parent)
    gtk_window_set_modal(result, if modal: TrueC else: FalseC)

proc footerBox*(buttons: openArray[(string, proc ())]): pointer =
  ## A right-aligned row of buttons.
  result = hbox(8)
  gtk_widget_set_halign(result, GtkAlignEnd)
  for (caption, action) in buttons:
    let button = gtk_button_new_with_label(caption.cstring)
    onClicked(button, action)
    gtk_box_append(result, button)
