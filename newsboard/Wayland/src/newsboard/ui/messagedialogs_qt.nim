## The small message window and the debug report window of the Wayland version (twins of the GTK ones).

import i18n
import qtwidgets

# ---------------------------------------------------------------- message window

var gMessageOpen: bool

proc showMessageDialog*(owner: Widget, title, heading, detail: string) =
  ## A small message with one OK button, for a result the reader must not overlook (e.g. a feed that could not be added).
  if gMessageOpen: return
  gMessageOpen = true
  let window = newWindow(title, 460, 200, owner, true)
  let content = vbox(10)
  margins(content, Pad)
  append(content, newLabel(heading, wrap = true))
  if detail.len > 0:
    append(content, newHelp(tr("Address")))
    append(content, newLabel(detail, wrap = true))
  appendStretch(content)
  append(content, footerBox([("OK", proc () = close(window))]))
  setChild(window, content)
  onDestroyed(window, proc () = gMessageOpen = false)
  present(window)

# ---------------------------------------------------------------- debug window

var gDebugOpen: bool

proc showDebugDialog*(owner: Widget, report: string) =
  if gDebugOpen: return
  gDebugOpen = true
  let window = newWindow("Debug", 640, 530, owner, true)
  let content = vbox(8)
  margins(content, Pad)
  let view = newTextView(report)
  expand(view, true, true)
  append(content, view)
  append(content, footerBox([(tr("Close"), proc () = close(window))]))
  setChild(window, content)
  onDestroyed(window, proc () = gDebugOpen = false)
  present(window)
