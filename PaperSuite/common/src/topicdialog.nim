## PaperDesk's topic dialog: name, keywords (one per line), optional subject. A glass dialog like the feed list
## (glassui), so only the programs import this module; `host.nim` and the tests do not. Texts are German.
##
##   showTopicDialog(window, topic, isNew, categories, save)   # returns at once; OK calls save(topic):
##                                                             # "" closes the dialog, anything else is shown in it
import std/strutils
import winim/lean
import glassui/[glassdialog, imguilite]
import topics

const
  Width = 520'i32
  Height = 500'i32
  Margin = 18'f32
  FooterH = 32'f32
  FooterMargin = 14'f32
  TermsH = 150'f32
  AnySubject = "alle Fächer"

type
  TopicDialog = ref object
    dialog: GlassDialog
    isNew: bool
    name, terms: string          ## ImGui edit buffers
    fixedName: string            ## editing: the name stays
    cats: seq[string]            ## "" first = any subject
    cat: int
    status: string
    save: proc (t: Topic): string

var
  gDlg: TopicDialog
  gOpen: bool

proc topicDialogWindow*(): HWND = (if gOpen: gDlg.dialog.hwnd else: HWND(0))
  ## For the self test (screenshot, closing).

proc draw(dialogState: TopicDialog, dialog: GlassDialog) =
  let w = Width.float32 - 2 * Margin
  var y = 58'f32
  cursor(Margin, y); text("Name")
  y += 24
  cursor(Margin, y)
  if dialogState.isNew: (itemWidth(w); discard input("##name", dialogState.name))
  else: textMuted(dialogState.fixedName)
  y += 40
  cursor(Margin, y); text("Keywords – eins pro Zeile")
  y += 24
  cursor(Margin, y); discard inputMultiline("##terms", dialogState.terms, w, TermsH)
  y += TermsH + 8
  cursor(Margin, y)
  help("Ein Keyword trifft, wenn jedes seiner Wörter einen Wortanfang in Titel oder Abstract trifft " &
       "(„fuzz“ findet „Fuzzing“). Ein Paper gehört zum Thema, wenn eines der Keywords trifft.", w)
  y += 62
  cursor(Margin, y + 4); text("Fach")
  cursor(Margin + 60, y); itemWidth(220)
  var labels = dialogState.cats
  labels[0] = AnySubject
  discard combo("##cat", labels, dialogState.cat)

  let footerY = Height.float32 - FooterMargin - FooterH
  if dialogState.status.len > 0:
    cursor(Margin, footerY - 30); textStatus(dialogState.status, false, w)
  cursor(Width.float32 - FooterMargin - 90 - 8 - 84, footerY)
  if button("OK", 84, FooterH):
    let topic = Topic(name: (if dialogState.isNew: fromBuffer(dialogState.name) else: dialogState.fixedName), terms: @[fromBuffer(dialogState.terms)],
                  category: dialogState.cats[dialogState.cat])
    dialogState.status = dialogState.save(topic)
    if dialogState.status.len == 0: dialog.requestClose()
  sameLine()
  if button("Abbrechen", 90, FooterH): dialog.requestClose()

proc showTopicDialog*(owner: HWND, topic: Topic, isNew: bool, categories: seq[string], save: proc (edited: Topic): string) =
  ## Non-blocking (modal for the main window). `topic` fills the fields; editing (not `isNew`) keeps its name.
  if gOpen:
    discard SetForegroundWindow(gDlg.dialog.hwnd)
    return
  gOpen = true
  let dialogState = TopicDialog(isNew: isNew, name: toBuffer(topic.name, 256), terms: toBuffer(topic.terms.join("\n")),
                      fixedName: topic.name, cats: @[""] & categories, save: save)
  if topic.category.len > 0:
    dialogState.cat = dialogState.cats.find(topic.category)
    if dialogState.cat < 0:
      dialogState.cats.add topic.category
      dialogState.cat = dialogState.cats.high
  gDlg = dialogState
  dialogState.dialog = openGlassDialog(owner, (if isNew: "Neues Thema beobachten" else: "Thema bearbeiten"), Width, Height, 40,
                             true, proc (dialog: GlassDialog) = draw(dialogState, dialog),
                             onClosed = proc () = gOpen = false)
