## PaperDesk's topic dialog on Wayland: the stand-in for ../../src/topicdialog.nim (ImGui on Windows). Name, keywords
## (one per line), optional subject; OK calls `save`: "" closes the dialog, anything else is shown in it.
import std/strutils
import qtwidgets
import topics

const AnySubject = "alle Fächer"

var dialog: Widget

proc showTopicDialog*(owner: pointer, topic: Topic, isNew: bool, categories: seq[string],
                      save: proc (edited: Topic): string) =
  ## Non-blocking, modal for the main window. Editing (not `isNew`) keeps the topic's name.
  if dialog != nil:
    present(dialog)
    return
  var cats = @[""] & categories
  var selected = 0
  if topic.category.len > 0:
    selected = cats.find(topic.category)
    if selected < 0:
      cats.add topic.category
      selected = cats.high
  let window = newWindow(if isNew: "Neues Thema beobachten" else: "Thema bearbeiten", 520, 500, owner, true)
  dialog = window
  var form = newForm()
  let name = if isNew: newEntry(topic.name) else: newLabel(topic.name)
  form.addRow("Name", name)
  let terms = newMultiLine(topic.terms.join("\n"), 150)
  form.addRow("Keywords", terms, "Eins pro Zeile. Ein Keyword trifft, wenn jedes seiner Wörter einen Wortanfang in Titel " &
              "oder Abstract trifft („fuzz“ findet „Fuzzing“). Ein Paper gehört zum Thema, wenn eines der Keywords trifft.")
  var labels = cats
  labels[0] = AnySubject
  let subject = newDropDown(labels, selected)
  form.addRow("Fach", subject)
  form.finish()
  let status = newLabel("", wrap = true)
  let content = vbox(8)
  append(content, form.grid)
  append(content, status)
  let cancel: proc () = proc () = close(window)
  let ok: proc () = proc () =
    let edited = Topic(name: (if isNew: textOf(name) else: topic.name), terms: @[textOf(terms)],
                       category: cats[clamp(selectedOf(subject), 0, cats.high)])
    let message = save(edited)
    if message.len == 0: close(window) else: setText(status, message)
  let footer = footerBox([("Abbrechen", cancel), ("OK", ok)])
  margins(footer, 12)
  append(content, footer)
  setChild(window, content)
  onDestroyed(window, proc () = dialog = nil)
  present(window)

proc topicDialogOpen*(): bool = dialog != nil

proc topicDialogWidget*(): Widget = dialog   ## the open dialog (self test: screenshot), nil when none
