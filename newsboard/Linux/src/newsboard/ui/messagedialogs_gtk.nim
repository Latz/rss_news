## The small message window and the debug report window of the Linux version.

import gtk4
import i18n
import ./gtkwidgets

# ---------------------------------------------------------------- message window

var gMessageOpen: bool

proc showMessageDialog*(owner: pointer, title, heading, detail: string) =
  ## A small message with one OK button, for a result the reader must not overlook (e.g. a feed that could not be added).
  if gMessageOpen: return
  gMessageOpen = true
  let window = newWindow(title, 460, 200, owner, true)
  let content = vbox(10)
  margins(content, Pad)
  gtk_box_append(content, newLabel(heading, wrap = true))
  if detail.len > 0:
    gtk_box_append(content, newHelp(tr("Address")))
    let detailLabel = newLabel(detail, wrap = true)
    gtk_label_set_selectable(detailLabel, TrueC)
    gtk_box_append(content, detailLabel)
  let spacer = gtk_label_new("")
  gtk_widget_set_vexpand(spacer, TrueC)
  gtk_box_append(content, spacer)
  gtk_box_append(content, footerBox([("OK", proc () = gtk_window_destroy(window))]))
  gtk_window_set_child(window, content)
  proc closed(widget: pointer, data: pointer) {.cdecl.} =
    discard widget; discard data
    gMessageOpen = false
  connect(window, "destroy", closed)
  gtk_window_present(window)

# ---------------------------------------------------------------- debug window

var gDebugOpen: bool

proc showDebugDialog*(owner: pointer, report: string) =
  if gDebugOpen: return
  gDebugOpen = true
  let window = newWindow("Debug", 640, 530, owner, true)
  let content = vbox(8)
  margins(content, Pad)
  let view = gtk_text_view_new()
  gtk_text_view_set_editable(view, FalseC)
  gtk_text_view_set_monospace(view, TrueC)
  gtk_text_view_set_wrap_mode(view, 2)
  gtk_text_buffer_set_text(gtk_text_view_get_buffer(view), report.cstring, -1)
  let scroller = gtk_scrolled_window_new()
  gtk_scrolled_window_set_child(scroller, view)
  gtk_widget_set_vexpand(scroller, TrueC)
  gtk_box_append(content, scroller)
  gtk_box_append(content, footerBox([(tr("Close"), proc () = gtk_window_destroy(window))]))
  gtk_window_set_child(window, content)
  proc closed(widget: pointer, data: pointer) {.cdecl.} =
    discard widget; discard data
    gDebugOpen = false
  connect(window, "destroy", closed)
  gtk_window_present(window)
