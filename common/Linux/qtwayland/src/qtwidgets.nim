## Small Qt widget helpers for the settings windows of the Wayland programs, with the API of newsboard's GTK
## gtkwidgets.nim (labels, entries, spin boxes, a two-column form, windows, a button footer). Widgets are plain QWidget
## pointers; signals run Nim closures kept in `gActions` (qtkit.h connects them with lambdas). `registerAction` gives
## the index for the programs' own menus and tray entries.

from std/hashes import hash
import std/os

const glue = currentSourcePath().parentDir / "qtkit.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

const Pad* = 12

type Widget* = pointer

var gActions*: seq[proc ()]   ## closures behind button clicks and the like; the signal hands over the index

proc runAction(index: cint) {.cdecl.} =
  if index >= 0 and index < gActions.len and gActions[index] != nil: gActions[index]()

proc c_free(p: cstring) {.importc: "free", header: "<stdlib.h>".}
proc takeString(p: cstring): string =
  result = $p
  c_free(p)

{.push header: glue.}
proc nbSetActionRunner(f: proc (index: cint) {.cdecl.}) {.importcpp: "qk::setActionRunner(@)".}
proc nbOnSignal(w: Widget, kind, action: cint) {.importcpp: "qk::onSignal((QWidget*)#, #, #)".}
proc nbLater(ms, action: cint) {.importcpp: "qk::later(@)".}
proc nbRepeat(owner: Widget, ms, action: cint): pointer {.importcpp: "qk::repeat((QWidget*)#, #, #)".}
proc nbStopRepeat(timer: pointer) {.importcpp: "qk::stopRepeat((QTimer*)#)".}
proc nbBox(vertical: bool, spacing: cint): Widget {.importcpp: "qk::box(@)".}
proc nbBoxAppend(box, child: Widget) {.importcpp: "qk::boxAppend((QWidget*)#, (QWidget*)#)".}
proc nbBoxStretch(box: Widget) {.importcpp: "qk::boxStretch((QWidget*)#)".}
proc nbBoxRemove(box, child: Widget) {.importcpp: "qk::boxRemove((QWidget*)#, (QWidget*)#)".}
proc nbMargins(w: Widget, all: cint) {.importcpp: "qk::margins((QWidget*)#, #)".}
proc nbAlignRight(box: Widget) {.importcpp: "qk::alignRight((QWidget*)#)".}
proc nbLabel(text: cstring, wrap: bool): Widget {.importcpp: "qk::label(@)".}
proc nbHelp(text: cstring): Widget {.importcpp: "qk::help(@)".}
proc nbHeading(text: cstring): Widget {.importcpp: "qk::heading(@)".}
proc nbSetText(w: Widget, text: cstring) {.importcpp: "qk::setText((QWidget*)#, #)".}
proc nbTextOf(w: Widget): cstring {.importcpp: "qk::textOf((QWidget*)#)".}
proc nbEntry(text: cstring, password: bool): Widget {.importcpp: "qk::entry(@)".}
proc nbSetPlaceholder(w: Widget, text: cstring) {.importcpp: "qk::setPlaceholder((QWidget*)#, #)".}
proc nbSetVisibleText(w: Widget, visible: bool) {.importcpp: "qk::setVisibleText((QWidget*)#, #)".}
proc nbCheck(text: cstring, active: bool): Widget {.importcpp: "qk::check(@)".}
proc nbRadio(text: cstring, active: bool): Widget {.importcpp: "qk::radio(@)".}
proc nbRadioGroup(radios: ptr Widget, n: cint) {.importcpp: "qk::radioGroup((QWidget**)#, #)".}
proc nbIsActive(w: Widget): bool {.importcpp: "qk::isActive((QWidget*)#)".}
proc nbSetActive(w: Widget, on: bool) {.importcpp: "qk::setActive((QWidget*)#, #)".}
proc nbButton(text: cstring): Widget {.importcpp: "qk::button(@)".}
proc nbSetDefault(w: Widget) {.importcpp: "qk::setDefault((QWidget*)#)".}
proc nbSpin(low, high, value: cint): Widget {.importcpp: "qk::spin(@)".}
proc nbSpinValue(w: Widget): cint {.importcpp: "qk::spinValue((QWidget*)#)".}
proc nbDropDown(items: cstringArray, n, selected: cint): Widget {.importcpp: "qk::dropDown((const char**)#, #, #)".}
proc nbSelectedOf(w: Widget): cint {.importcpp: "qk::selectedOf((QWidget*)#)".}
proc nbSetSelected(w: Widget, index: cint) {.importcpp: "qk::setSelected((QWidget*)#, #)".}
proc nbMultiLine(text: cstring, height: cint): Widget {.importcpp: "qk::multiLine(@)".}
proc nbTextView(text: cstring, monospace: bool): Widget {.importcpp: "qk::textView(@)".}
proc nbSlider(low, high, value: cint): Widget {.importcpp: "qk::slider(@)".}
proc nbSliderValue(w: Widget): cint {.importcpp: "qk::sliderValue((QWidget*)#)".}
proc nbScroller(content: Widget): Widget {.importcpp: "qk::scroller((QWidget*)#)".}
proc nbForm(): Widget {.importcpp: "qk::form()".}
proc nbFormAttach(form, child: Widget, row, column, columns: cint) {.importcpp: "qk::formAttach((QWidget*)#, (QWidget*)#, #, #, #)".}
proc nbFormStretch(form: Widget, row: cint) {.importcpp: "qk::formStretch((QWidget*)#, #)".}
proc nbNotebook(): Widget {.importcpp: "qk::notebook()".}
proc nbNotebookAdd(notebook, page: Widget, title: cstring) {.importcpp: "qk::notebookAdd((QWidget*)#, (QWidget*)#, #)".}
proc nbWindow(title: cstring, width, height: cint, parent: Widget, modal: bool): Widget {.importcpp: "qk::window(#, #, #, (QWidget*)#, #)".}
proc nbWindowSetChild(window, content: Widget) {.importcpp: "qk::windowSetChild((QWidget*)#, (QWidget*)#)".}
proc nbWindowPresent(window: Widget) {.importcpp: "qk::windowPresent((QWidget*)#)".}
proc nbWindowClose(window: Widget) {.importcpp: "qk::windowClose((QWidget*)#)".}
proc nbSetEnabled(w: Widget, on: bool) {.importcpp: "qk::setEnabled((QWidget*)#, #)".}
proc nbSetMinWidth(w: Widget, width: cint) {.importcpp: "qk::setMinWidth((QWidget*)#, #)".}
proc nbSetExpand(w: Widget, horizontal, vertical: bool) {.importcpp: "qk::setExpand((QWidget*)#, #, #)".}
{.pop.}

proc initWidgetKit*() = nbSetActionRunner(runAction)   ## once, before the first dialog

proc registerAction*(action: proc ()): cint =
  ## The index under which nbglue.h calls `action` (menus, tray).
  gActions.add action
  cint(gActions.high)

proc onClicked*(widget: Widget, action: proc ()) = nbOnSignal(widget, 0, registerAction(action))
proc onToggled*(widget: Widget, action: proc ()) = nbOnSignal(widget, 1, registerAction(action))
proc onSelected*(widget: Widget, action: proc ()) = nbOnSignal(widget, 2, registerAction(action))   ## drop-down choice
proc onValue*(widget: Widget, action: proc ()) = nbOnSignal(widget, 3, registerAction(action))      ## slider / spin box
proc onDestroyed*(widget: Widget, action: proc ()) = nbOnSignal(widget, 4, registerAction(action))
proc onReturn*(widget: Widget, action: proc ()) = nbOnSignal(widget, 5, registerAction(action))     ## Enter in an entry

proc runLater*(action: proc (), ms = 30) =
  ## After the current event (and a repaint): e.g. a status text shows before a blocking request starts.
  nbLater(cint(ms), registerAction(action))

type Repeat* = pointer

proc every*(owner: Widget, ms: int, action: proc ()): Repeat =
  ## `action` every `ms` until stop(...) or `owner` closes.
  nbRepeat(owner, cint(ms), registerAction(action))

proc stop*(timer: Repeat) = nbStopRepeat(timer)

proc margins*(widget: Widget, all: int) = nbMargins(widget, cint(all))
proc vbox*(spacing = 8): Widget = nbBox(true, cint(spacing))
proc hbox*(spacing = 8): Widget = nbBox(false, cint(spacing))
proc append*(box, child: Widget) = nbBoxAppend(box, child)
proc appendStretch*(box: Widget) = nbBoxStretch(box)
proc remove*(box, child: Widget) = nbBoxRemove(box, child)

proc newLabel*(text: string, wrap = false): Widget = nbLabel(text.cstring, wrap)
proc newHelp*(text: string): Widget = nbHelp(text.cstring)       ## a small dimmed explanation under a field
proc newHeading*(text: string): Widget = nbHeading(text.cstring)
proc setText*(widget: Widget, text: string) = nbSetText(widget, text.cstring)
proc textOf*(widget: Widget): string = takeString(nbTextOf(widget))

proc newEntry*(text: string, password = false): Widget = nbEntry(text.cstring, password)
proc setPlaceholder*(entry: Widget, text: string) = nbSetPlaceholder(entry, text.cstring)
proc showText*(entry: Widget, visible: bool) = nbSetVisibleText(entry, visible)   ## a password field in clear text

proc newCheck*(text: string, active: bool): Widget = nbCheck(text.cstring, active)
proc newRadio*(text: string, active: bool): Widget = nbRadio(text.cstring, active)
proc radioGroup*(radios: openArray[Widget]) =
  var list = @radios
  if list.len > 0: nbRadioGroup(addr list[0], cint(list.len))
proc isActive*(check: Widget): bool = nbIsActive(check)
proc setActive*(check: Widget, on: bool) = nbSetActive(check, on)

proc newButton*(text: string): Widget = nbButton(text.cstring)
proc makeDefault*(button: Widget) = nbSetDefault(button)

proc newSpin*(low, high, value: int): Widget = nbSpin(cint(low), cint(high), cint(value))
proc spinValue*(spin: Widget): int = nbSpinValue(spin).int

proc newDropDown*(items: openArray[string], selected: int): Widget =
  let strings = allocCStringArray(@items)
  result = nbDropDown(strings, cint(items.len), cint(selected))
  deallocCStringArray(strings)
proc selectedOf*(dropDown: Widget): int = nbSelectedOf(dropDown).int
proc select*(dropDown: Widget, index: int) = nbSetSelected(dropDown, cint(index))

proc newMultiLine*(text: string, height: int): Widget = nbMultiLine(text.cstring, cint(height))
proc newTextView*(text: string, monospace = true): Widget = nbTextView(text.cstring, monospace)   ## read only
proc newSlider*(low, high, value: int): Widget = nbSlider(cint(low), cint(high), cint(value))
proc sliderValue*(slider: Widget): int = nbSliderValue(slider).int
proc newScroller*(content: Widget): Widget = nbScroller(content)

type Form* = object
  grid*: Widget
  rows*: int

proc newForm*(): Form =
  result.grid = nbForm()
  margins(result.grid, Pad)

proc addRow*(form: var Form, caption: string, field: Widget, hint = "") =
  ## "Caption | field" and, under the field, an optional dimmed hint.
  nbFormAttach(form.grid, newLabel(caption), cint(form.rows), 0, 1)
  nbFormAttach(form.grid, field, cint(form.rows), 1, 1)
  inc form.rows
  if hint.len > 0:
    nbFormAttach(form.grid, newHelp(hint), cint(form.rows), 1, 1)
    inc form.rows

proc addWide*(form: var Form, widget: Widget) =
  nbFormAttach(form.grid, widget, cint(form.rows), 0, 2)
  inc form.rows

proc finish*(form: var Form) =
  ## The rows stay at the top; the free space goes below them.
  nbFormStretch(form.grid, cint(form.rows))

proc newNotebook*(): Widget = nbNotebook()
proc addPage*(notebook, page: Widget, title: string) = nbNotebookAdd(notebook, page, title.cstring)

proc newWindow*(title: string, width, height: int, parent: Widget, modal: bool): Widget =
  ## A dialog window (transient for `parent`); it is deleted when closed.
  nbWindow(title.cstring, cint(width), cint(height), parent, modal)
proc setChild*(window, content: Widget) = nbWindowSetChild(window, content)
proc present*(window: Widget) = nbWindowPresent(window)
proc close*(window: Widget) = nbWindowClose(window)

proc setSensitive*(widget: Widget, on: bool) = nbSetEnabled(widget, on)
proc setMinWidth*(widget: Widget, width: int) = nbSetMinWidth(widget, cint(width))
proc expand*(widget: Widget, horizontal = true, vertical = false) = nbSetExpand(widget, horizontal, vertical)

proc footerBox*(buttons: openArray[(string, proc ())]): Widget =
  ## A right-aligned row of buttons.
  result = hbox(8)
  appendStretch(result)
  for (caption, action) in buttons:
    let button = newButton(caption)
    onClicked(button, action)
    append(result, button)
