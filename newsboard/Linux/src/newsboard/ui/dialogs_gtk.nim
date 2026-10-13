## The settings windows of the Linux version, built from plain GTK 4 widgets: the settings window (feeds, AI & rating,
## categories, FeedDaemon), the advanced settings, the debug report and a small message window. They follow the
## desktop theme and are modal where the Windows version blocks its owner. The data handling is the shared one
## (ui/dialogkit.nim: SettingsServices, mergeDraft, cleanFeeds, ...).

import std/[strutils, sequtils]
import ./gtk4
import newsboard/[config, model, i18n]
import newsboard/ai/aiservice
from newsboard/fetcher import checkFeed, DefaultUserAgent
import newsboard/ui/[dialogkit, themecolors]

const
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]
  FeedCheckTimeoutSec = 10
  Pad = 12.cint

# ---------------------------------------------------------------- small widget helpers

var gActions: seq[proc ()]   ## closures behind button clicks and the like; the signal's data pointer is the index

proc actionCallback(widget: pointer, data: pointer) {.cdecl.} =
  gActions[cast[int](data)]()

proc onActivate(widget: pointer, signal: cstring, action: proc ()) =
  gActions.add action
  discard g_signal_connect_data(widget, signal, cast[pointer](actionCallback), cast[pointer](gActions.high), nil, 0)

proc onClicked(widget: pointer, action: proc ()) = onActivate(widget, "clicked", action)
proc onToggled(widget: pointer, action: proc ()) = onActivate(widget, "toggled", action)

proc margins(widget: pointer, all: cint) =
  gtk_widget_set_margin_start(widget, all); gtk_widget_set_margin_end(widget, all)
  gtk_widget_set_margin_top(widget, all); gtk_widget_set_margin_bottom(widget, all)

proc vbox(spacing: cint = 8): pointer = gtk_box_new(GtkOrientationVertical, spacing)
proc hbox(spacing: cint = 8): pointer = gtk_box_new(GtkOrientationHorizontal, spacing)

proc newLabel(text: string, wrap = false): pointer =
  result = gtk_label_new(text.cstring)
  gtk_label_set_xalign(result, 0)
  if wrap:
    gtk_label_set_wrap(result, TrueC)
    gtk_label_set_max_width_chars(result, 60)

proc newHelp(text: string): pointer =
  ## A small dimmed explanation under a field.
  result = newLabel(text, wrap = true)
  gtk_widget_add_css_class(result, "dim-label")
  gtk_widget_add_css_class(result, "caption")

proc newHeading(text: string): pointer =
  result = newLabel(text)
  gtk_widget_add_css_class(result, "heading")

proc newEntry(text: string, password = false): pointer =
  result = gtk_entry_new()
  gtk_editable_set_text(result, text.cstring)
  if password: gtk_entry_set_visibility(result, FalseC)
  gtk_widget_set_hexpand(result, TrueC)

proc textOf(entry: pointer): string = $gtk_editable_get_text(entry)

proc newCheck(text: string, active: bool): pointer =
  result = gtk_check_button_new_with_label(text.cstring)
  gtk_check_button_set_active(result, if active: TrueC else: FalseC)

proc isActive(check: pointer): bool = gtk_check_button_get_active(check) != 0

proc newSpin(low, high, value: int): pointer =
  result = gtk_spin_button_new_with_range(low.cdouble, high.cdouble, 1)
  gtk_spin_button_set_value(result, value.cdouble)

proc spinValue(spin: pointer): int = gtk_spin_button_get_value_as_int(spin).int

proc newDropDown(items: openArray[string], selected: int): pointer =
  let strings = allocCStringArray(@items)
  result = gtk_drop_down_new_from_strings(cast[pointer](strings))
  deallocCStringArray(strings)
  gtk_drop_down_set_selected(result, if selected < 0: 0xFFFFFFFF'u32 else: selected.cuint)   # GTK_INVALID_LIST_POSITION

proc selectedOf(dropDown: pointer): int = gtk_drop_down_get_selected(dropDown).int

type MultiLine = object
  scroller, view: pointer

proc newMultiLine(text: string, height: cint): MultiLine =
  result.view = gtk_text_view_new()
  gtk_text_view_set_wrap_mode(result.view, 2)   # GTK_WRAP_WORD_CHAR
  gtk_text_buffer_set_text(gtk_text_view_get_buffer(result.view), text.cstring, -1)
  result.scroller = gtk_scrolled_window_new()
  gtk_scrolled_window_set_child(result.scroller, result.view)
  gtk_scrolled_window_set_min_content_height(result.scroller, height)
  gtk_widget_set_hexpand(result.scroller, TrueC)

proc textOf(area: MultiLine): string =
  var startIter, endIter: array[16, pointer]   # GtkTextIter is an opaque 80-byte struct
  let buffer = gtk_text_view_get_buffer(area.view)
  gtk_text_buffer_get_start_iter(buffer, addr startIter)
  gtk_text_buffer_get_end_iter(buffer, addr endIter)
  let raw = gtk_text_buffer_get_text(buffer, addr startIter, addr endIter, FalseC)
  result = $raw
  g_free(raw)

type Form = object
  grid: pointer
  rows: cint

proc newForm(): Form =
  result.grid = gtk_grid_new()
  gtk_grid_set_row_spacing(result.grid, 8)
  gtk_grid_set_column_spacing(result.grid, 12)
  margins(result.grid, Pad)

proc addRow(form: var Form, caption: string, field: pointer, hint = "") =
  ## "Caption | field" and, under the field, an optional dimmed hint.
  let captionLabel = newLabel(caption)
  gtk_widget_set_valign(captionLabel, GtkAlignStart)
  gtk_grid_attach(form.grid, captionLabel, 0, form.rows, 1, 1)
  gtk_grid_attach(form.grid, field, 1, form.rows, 1, 1)
  inc form.rows
  if hint.len > 0:
    gtk_grid_attach(form.grid, newHelp(hint), 1, form.rows, 1, 1)
    inc form.rows

proc addWide(form: var Form, widget: pointer) =
  gtk_grid_attach(form.grid, widget, 0, form.rows, 2, 1)
  inc form.rows

proc newWindow(title: string, width, height: cint, parent: pointer, modal: bool): pointer =
  result = gtk_window_new()
  gtk_window_set_title(result, title.cstring)
  gtk_window_set_default_size(result, width, height)
  if parent != nil:
    gtk_window_set_transient_for(result, parent)
    gtk_window_set_modal(result, if modal: TrueC else: FalseC)

proc footerBox(buttons: openArray[(string, proc ())]): pointer =
  ## A right-aligned row of buttons.
  result = hbox(8)
  gtk_widget_set_halign(result, GtkAlignEnd)
  for (caption, action) in buttons:
    let button = gtk_button_new_with_label(caption.cstring)
    onClicked(button, action)
    gtk_box_append(result, button)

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
  proc closed(widget: pointer, data: pointer) {.cdecl.} = gMessageOpen = false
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
  proc closed(widget: pointer, data: pointer) {.cdecl.} = gDebugOpen = false
  connect(window, "destroy", closed)
  gtk_window_present(window)

# ---------------------------------------------------------------- advanced settings

type
  AdvancedResult = object
    ## What the advanced window hands back into the settings window's draft.
    reasoning: bool
    maxAgeHours, maxBatch, snippetChars: int

var gAdvancedOpen: bool

proc languageItems(): seq[string] =
  result.add(tr("Automatic"))
  for choice in languageChoices(): result.add(choice.name)

proc languageCode(index: int): string =
  let choices = languageChoices()
  if index <= 0 or index > choices.len: AutoSetting else: choices[index - 1].code

proc languageIndex(code: string): int =
  for index, choice in languageChoices():
    if cmpIgnoreCase(choice.code, code) == 0: return index + 1
  0

proc topicsLine(topics: seq[string]): string =
  if topics.len == 0: tr("(nothing learned yet)") else: topics.join(", ")

proc showAdvancedDialog(owner: pointer, draft: AiSettings, services: SettingsServices,
                        apply: proc (updated: AiSettings)) =
  if gAdvancedOpen: return
  gAdvancedOpen = true
  let window = newWindow(tr("Advanced settings"), 560, 520, owner, true)
  let content = vbox(8)
  margins(content, Pad)
  let notebook = gtk_notebook_new()
  gtk_widget_set_vexpand(notebook, TrueC)
  gtk_box_append(content, notebook)
  let status = newHelp("")

  let originalOpacity = if services.getOpacity.isNil: DefaultWindowOpacity else: services.getOpacity()
  let originalTheme = if services.getTheme.isNil: ord(tmAuto) else: services.getTheme()
  let originalLanguage = if services.getLanguage.isNil: AutoSetting else: services.getLanguage()
  var committed = false

  # -- Analysis ------------------------------------------------------------------------------------
  var analysis = newForm()
  analysis.addWide(newHeading(tr("Analysis & behaviour")))
  let reasoning = newCheck(tr("Request a reason for each score"), draft.reasoning)
  analysis.addRow("", reasoning, tr("Shown with the main story as “Why: …” and costs additional output tokens."))
  let maxAge = newSpin(0, 720, draft.maxAgeHours)
  let batch = newSpin(1, 100, draft.maxBatch)
  let snippet = newSpin(0, 800, draft.snippetChars)
  proc collect(): AiSettings =
    result = draft
    result.reasoning = isActive(reasoning)
    result.maxAgeHours = spinValue(maxAge)
    result.maxBatch = spinValue(batch)
    result.snippetChars = spinValue(snippet)
  let rerate = gtk_button_new_with_label(tr("Re-rate all stories").cstring)
  gtk_widget_set_halign(rerate, GtkAlignStart)
  onClicked(rerate, proc () =
    let count = if services.onRerate.isNil: 0 else: services.onRerate(collect())
    gtk_label_set_text(status, (if count == 0: tr("Nothing to rate (or AI off / no key).")
                                else: trn("Re-rating started: {0} story.", "Re-rating started: {0} stories.", count)).cstring))
  analysis.addRow("", rerate, tr("Uses the current settings and rates the newest stories again."))
  discard gtk_notebook_append_page(notebook, analysis.grid, gtk_label_new(tr("Analysis").cstring))

  # -- Learned -------------------------------------------------------------------------------------
  var learned = newForm()
  learned.addWide(newHeading(tr("Learned behaviour & history")))
  let boost = newLabel("", wrap = true)
  let suppress = newLabel("", wrap = true)
  proc showTopics() =
    let hints = if services.getTopics.isNil: TopicHints() else: services.getTopics()
    gtk_label_set_text(boost, topicsLine(hints.boost).cstring)
    gtk_label_set_text(suppress, topicsLine(hints.suppress).cstring)
  showTopics()
  learned.addRow(tr("More of this:"), boost)
  learned.addRow(tr("Less of this:"), suppress)
  let clearClicks = gtk_button_new_with_label(tr("Clear click history").cstring)
  let resetTopics = gtk_button_new_with_label(tr("Reset learned topics").cstring)
  onClicked(clearClicks, proc () =
    let count = if services.onClearClicks.isNil: 0 else: services.onClearClicks()
    gtk_label_set_text(status, trn("Click history cleared ({0} entry).", "Click history cleared ({0} entries).", count).cstring))
  onClicked(resetTopics, proc () =
    if not services.onResetTopics.isNil: services.onResetTopics()
    showTopics()
    gtk_label_set_text(status, tr("Learned topics reset.").cstring))
  let learnedButtons = hbox(8)
  gtk_box_append(learnedButtons, clearClicks)
  gtk_box_append(learnedButtons, resetTopics)
  learned.addWide(learnedButtons)
  discard gtk_notebook_append_page(notebook, learned.grid, gtk_label_new(tr("Learned").cstring))

  # -- Appearance ----------------------------------------------------------------------------------
  var looks = newForm()
  looks.addWide(newHeading(tr("Colour scheme")))
  let themeDark = newCheck(tr("Dark"), originalTheme == ord(tmDark))
  let themeLight = newCheck(tr("Light"), originalTheme == ord(tmLight))
  let themeAuto = newCheck(tr("Automatic"), originalTheme == ord(tmAuto))
  gtk_check_button_set_group(themeLight, themeDark)
  gtk_check_button_set_group(themeAuto, themeDark)
  let themeBox = hbox(16)
  for radio in [themeDark, themeLight, themeAuto]: gtk_box_append(themeBox, radio)
  looks.addWide(themeBox)
  proc chosenTheme(): int =
    if isActive(themeDark): ord(tmDark) elif isActive(themeLight): ord(tmLight) else: ord(tmAuto)
  for radio in [themeDark, themeLight, themeAuto]:
    onToggled(radio, proc () =
      if not services.onTheme.isNil: services.onTheme(chosenTheme(), false))   # live: the main window switches at once
  looks.addWide(newHeading("Sprache / Language"))
  let language = newDropDown(languageItems(), languageIndex(originalLanguage))
  looks.addWide(language)
  discard g_signal_connect_data(language, "notify::selected", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add proc () =
    if not services.onLanguage.isNil: services.onLanguage(languageCode(selectedOf(language)), false)   # live: every text switches at once
    gtk_label_set_text(status, tr("New AI ratings appear in the new language; “Re-rate all stories” updates the existing ones.").cstring)
  looks.addWide(newHeading(tr("Main window")))
  let opacity = gtk_scale_new_with_range(GtkOrientationHorizontal, MinWindowOpacity.cdouble, 100, 1)
  gtk_range_set_value(opacity, originalOpacity.cdouble)
  gtk_widget_set_hexpand(opacity, TrueC)
  discard g_signal_connect_data(opacity, "value-changed", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add proc () =
    if not services.onOpacity.isNil: services.onOpacity(gtk_range_get_value(opacity).int, false)   # live: follows while dragging
  looks.addRow(tr("Opacity"), opacity, tr("How much of the desktop shows through the main window (100 % = opaque)."))
  discard gtk_notebook_append_page(notebook, looks.grid, gtk_label_new(tr("Appearance").cstring))

  # -- Tuning --------------------------------------------------------------------------------------
  var tuningForm = newForm()
  let tuning = if services.getTuning.isNil: Tuning() else: services.getTuning()
  tuningForm.addWide(newHeading(tr("Main story & rows")))
  let heroMaxAge = newSpin(1, 24 * 14, tuning.heroMaxAgeHours)
  let heroHold = newSpin(0, 24, tuning.heroHoldHours)
  let heroBreak = newSpin(1, 10, tuning.heroBreakScore)
  let heroPenalty = newSpin(0, 100, tuning.heroAgePenaltyPct)
  let subRows = newSpin(5, 7, tuning.subRows)
  tuningForm.addRow(tr("Main story at most (hours old)"), heroMaxAge)
  tuningForm.addRow(tr("Main story stays at least (hours)"), heroHold)
  tuningForm.addRow(tr("Breaking score that replaces it"), heroBreak)
  tuningForm.addRow(tr("Age penalty per hour (1/100 point)"), heroPenalty)
  tuningForm.addRow(tr("Rows below the main story"), subRows)
  tuningForm.addWide(newHeading(tr("AI")))
  tuningForm.addRow(tr("Do not rate stories older than (hours)"), maxAge)
  tuningForm.addRow(tr("Stories per request"), batch)
  tuningForm.addRow(tr("Teaser characters per story"), snippet)
  discard gtk_notebook_append_page(notebook, tuningForm.grid, gtk_label_new(tr("Tuning").cstring))

  gtk_box_append(content, status)
  gtk_box_append(content, footerBox([
    ("OK", proc () =
      apply(collect())
      if not services.onTuning.isNil:
        services.onTuning(Tuning(heroMaxAgeHours: spinValue(heroMaxAge), heroHoldHours: spinValue(heroHold),
                                 heroBreakScore: spinValue(heroBreak), heroAgePenaltyPct: spinValue(heroPenalty),
                                 subRows: spinValue(subRows)))
      if not services.onOpacity.isNil: services.onOpacity(gtk_range_get_value(opacity).int, true)
      if not services.onTheme.isNil: services.onTheme(chosenTheme(), true)
      if not services.onLanguage.isNil: services.onLanguage(languageCode(selectedOf(language)), true)
      committed = true
      gtk_window_destroy(window)),
    (tr("Cancel"), proc () = gtk_window_destroy(window))]))
  gtk_window_set_child(window, content)
  # closed by Cancel / the window button: the live previews go back to the values from opening
  gActions.add proc () =
    gAdvancedOpen = false
    if committed: return
    if not services.onOpacity.isNil and gtk_range_get_value(opacity).int != originalOpacity: services.onOpacity(originalOpacity, false)
    if not services.onTheme.isNil and chosenTheme() != originalTheme: services.onTheme(originalTheme, false)
    if not services.onLanguage.isNil and languageCode(selectedOf(language)) != originalLanguage:
      services.onLanguage(originalLanguage, false)
  discard g_signal_connect_data(window, "destroy", cast[pointer](actionCallback), cast[pointer](gActions.high), nil, 0)
  gtk_window_present(window)

# ---------------------------------------------------------------- settings window

type FeedRowWidgets = ref object
  box, enabled, name, url: pointer
  category: string

var gSettingsOpen: bool

proc showSettingsDialog*(owner: pointer, services: SettingsServices) =
  if gSettingsOpen: return
  gSettingsOpen = true
  var draft = services.ai
  var keyShown = false
  let window = newWindow(tr("Settings"), 680, 600, owner, false)
  let content = vbox(8)
  margins(content, Pad)
  let notebook = gtk_notebook_new()
  gtk_widget_set_vexpand(notebook, TrueC)
  gtk_box_append(content, notebook)
  let status = newHelp("")
  proc setStatus(text: string) = gtk_label_set_text(status, text.cstring)

  # -- Feeds ---------------------------------------------------------------------------------------
  let feedsPage = vbox(8)
  margins(feedsPage, Pad)
  let feedList = vbox(4)
  let feedScroller = gtk_scrolled_window_new()
  gtk_scrolled_window_set_child(feedScroller, feedList)
  gtk_widget_set_vexpand(feedScroller, TrueC)
  gtk_box_append(feedsPage, feedScroller)
  var rows: seq[FeedRowWidgets]
  proc feedDefs(): seq[FeedDef] =
    for row in rows:
      result.add FeedDef(url: textOf(row.url), name: textOf(row.name), category: row.category, enabled: isActive(row.enabled))
  proc addRowWidgets(feed: FeedDef, atTop = false) =
    let row = FeedRowWidgets(category: feed.category)
    row.box = hbox(6)
    row.enabled = newCheck("", feed.enabled)
    row.name = newEntry(feed.name)
    gtk_widget_set_hexpand(row.name, FalseC)
    gtk_widget_set_size_request(row.name, 160, -1)
    row.url = newEntry(feed.url)
    let delete = gtk_button_new_with_label("✕")
    gtk_box_append(row.box, row.enabled)
    gtk_box_append(row.box, row.name)
    gtk_box_append(row.box, row.url)
    gtk_box_append(row.box, delete)
    onClicked(delete, proc () =
      gtk_box_remove(feedList, row.box)
      rows.keepItIf(it != row))
    gtk_box_append(feedList, row.box)
    if atTop: rows.insert(row, 0) else: rows.add(row)
  for feed in services.feeds: addRowWidgets(feed)
  let addBox = hbox(8)
  let newUrl = newEntry("")
  gtk_entry_set_placeholder_text(newUrl, "https://")
  let addButton = gtk_button_new_with_label(tr("Add").cstring)
  gtk_box_append(addBox, newUrl)
  gtk_box_append(addBox, addButton)
  gtk_box_append(feedsPage, addBox)
  gtk_box_append(feedsPage, newHelp(tr("Address of an RSS/Atom feed, checked when added. Changes to the list apply with OK.")))
  proc addableUrl(url: string): bool =
    ## Form and duplicate check (no network): a valid http(s) address that is not in the list yet.
    let before = cleanFeeds(feedDefs()).len
    var candidate = feedDefs()
    candidate.add(FeedDef(url: url, enabled: true))
    cleanFeeds(candidate).len > before
  proc finishAddFeed(url: string) =
    ## Only a feed that answers and parses is added, named after the feed's own title when it has one.
    let outcome = checkFeed(url, FeedCheckTimeoutSec, DefaultUserAgent, "")
    let problem = feedCheckMessage(outcome.status)
    if problem.len > 0:
      setStatus("")
      showMessageDialog(window, tr("Feed not added"), problem, url)   # not just the status line: it must not be overlooked
      return
    let before = cleanFeeds(feedDefs()).len
    var candidate = feedDefs()
    candidate.add(FeedDef(url: url, name: outcome.title.splitWhitespace().join(" "), enabled: true))
    let cleaned = cleanFeeds(candidate)
    if cleaned.len <= before:   # not addable after all (e.g. a duplicate)
      setStatus(tr("Not a valid http(s) address – or the feed is already in the list."))
      return
    let added = cleaned[^1]
    addRowWidgets(added, atTop = false)
    gtk_editable_set_text(newUrl, "")
    setStatus(trf("Feed found (“{0}”) – applies with OK.", added.name))
  onClicked(addButton, proc () =
    let url = textOf(newUrl).strip()
    if url.len == 0: return
    if not addableUrl(url):
      setStatus(tr("Not a valid http(s) address – or the feed is already in the list."))
      return
    setStatus(tr("Checking feed …"))
    # let the status text appear before the request blocks
    gActions.add proc () = finishAddFeed(url)
    proc later(data: pointer): gboolean {.cdecl.} =
      gActions[cast[int](data)]()
      FalseC
    discard g_idle_add(later, cast[pointer](gActions.high)))
  discard gtk_notebook_append_page(notebook, feedsPage, gtk_label_new("Feeds"))

  # -- AI & rating ---------------------------------------------------------------------------------
  var aiForm = newForm()
  let provider = newDropDown(providers(), providerIndexFor(draft.baseUrl))
  discard g_signal_connect_data(provider, "notify::selected", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add proc () =
    if selectedOf(provider) == 0: draft.baseUrl = DefaultBaseUrl   # "OpenAI": the official endpoint; a custom URL is set in settings.json
  aiForm.addRow(tr("Provider"), provider)
  let enabled = newCheck(tr("Enable AI rating"), draft.enabled)
  aiForm.addRow("", enabled)
  let apiKey = newEntry(draft.apiKey, password = true)
  let keyToggle = gtk_button_new_with_label(tr("Show").cstring)
  onClicked(keyToggle, proc () =
    keyShown = not keyShown
    gtk_entry_set_visibility(apiKey, if keyShown: TrueC else: FalseC)
    gtk_button_set_label(keyToggle, (if keyShown: tr("Hide") else: tr("Show")).cstring))
  let keyBox = hbox(6)
  gtk_box_append(keyBox, apiKey)
  gtk_box_append(keyBox, keyToggle)
  aiForm.addRow(tr("API key"), keyBox, tr("Leave empty to use the environment variable OPENAI_API_KEY"))
  let model = newEntry(draft.model)
  let presets = newDropDown(@Models, -1)
  discard g_signal_connect_data(presets, "notify::selected", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add proc () =
    let index = selectedOf(presets)
    if index >= 0 and index < Models.len: gtk_editable_set_text(model, Models[index].cstring)
  let modelBox = hbox(6)
  gtk_box_append(modelBox, model)
  gtk_box_append(modelBox, presets)
  aiForm.addRow(tr("Model"), modelBox)
  let interests = newMultiLine(draft.interests, 70)
  aiForm.addRow(tr("Interests"), interests.scroller, tr("e.g. energy transition, public transport. Matching stories are rated higher."))
  let minScoreSpin = newSpin(0, 10, clamp(draft.minScore, 0, 10))
  let minBox = hbox(8)
  gtk_box_append(minBox, minScoreSpin)
  gtk_box_append(minBox, newHelp(tr("0 = show all")))
  aiForm.addRow(tr("Minimum score"), minBox)
  let useClicks = newCheck(tr("Take my clicks into account"), draft.useClicks)
  aiForm.addRow(tr("Options"), useClicks)
  let preferred = newMultiLine(draft.preferredCategories.join("\n"), 60)
  let avoided = newMultiLine(draft.avoidedCategories.join("\n"), 60)
  let excluded = newMultiLine(draft.excludedTerms.join("\n"), 60)
  proc mainValues(): MainValues =
    MainValues(enabled: isActive(enabled), useClicks: isActive(useClicks), apiKey: textOf(apiKey).strip(),
               model: textOf(model).strip(), interests: textOf(interests).strip(), minScore: spinValue(minScoreSpin),
               preferredCategories: textOf(preferred).splitLines(), avoidedCategories: textOf(avoided).splitLines(),
               excludedTerms: textOf(excluded).splitLines())   # cleaned up by the caller
  proc currentSettings(): AiSettings = mergeDraft(draft, mainValues())
  let testButton = gtk_button_new_with_label(tr("Test connection").cstring)
  gtk_widget_set_halign(testButton, GtkAlignEnd)
  onClicked(testButton, proc () =
    let aiSettings = currentSettings()
    if effectiveApiKey(AiSettings(apiKey: aiSettings.apiKey)).len == 0:
      setStatus(tr("No API key given.")); return
    setStatus(tr("Testing …"))
    gActions.add proc () =
      var probe = aiSettings
      probe.enabled = true
      probe.timeoutSec = 20
      let sample = @[AiItem(id: 1, source: "Test", title: tr("New law on the energy transition passed"),
                            snippet: tr("Parliament passed a comprehensive package today.")),
                     AiItem(id: 2, source: "Test", title: tr("Local club celebrates anniversary"), snippet: "")]
      let outcome = rateBatch(probe, sample, services.categories, promptTexts())
      setStatus(if outcome.ok: tr("Connection OK – the model answers.") else: tr("Error: ") & outcome.error)
    proc later(data: pointer): gboolean {.cdecl.} =
      gActions[cast[int](data)]()
      FalseC
    discard g_idle_add(later, cast[pointer](gActions.high)))
  aiForm.addWide(testButton)
  discard gtk_notebook_append_page(notebook, aiForm.grid, gtk_label_new(tr("AI & rating").cstring))

  # -- Categories ----------------------------------------------------------------------------------
  var categoryForm = newForm()
  categoryForm.addWide(newHeading(tr("Preferred categories")))
  categoryForm.addWide(newHelp(tr("one per line · always first, +1 score · the AI fills the free tab places (at most 8)")))
  categoryForm.addWide(preferred.scroller)
  categoryForm.addWide(newHeading(tr("Show less often")))
  categoryForm.addWide(newHelp(tr("one per line · the opposite: -1 score")))
  categoryForm.addWide(avoided.scroller)
  categoryForm.addWide(newHeading(tr("Exclude")))
  categoryForm.addWide(newHelp(tr("one per line · category or keyword in the title (e.g. Sport, Football): hidden, not sent to the AI")))
  categoryForm.addWide(excluded.scroller)
  discard gtk_notebook_append_page(notebook, categoryForm.grid, gtk_label_new(tr("Categories").cstring))

  # -- FeedDaemon ----------------------------------------------------------------------------------
  var daemonForm = newForm()
  var localFound = false
  let localState = newLabel("")
  let useLocal = newCheck(tr("Use the local FeedDaemon"), services.daemon.initial.useLocal)
  let useRemote = newCheck(tr("Connect to an external FeedDaemon"), services.daemon.initial.useRemote)
  let daemonUrl = newEntry(services.daemon.initial.url)
  let daemonToken = newEntry(services.daemon.initial.token, password = true)
  let insecure = newCheck(tr("Ignore certificate errors (self-signed https)"), services.daemon.initial.insecure)
  let testResult = newLabel("", wrap = true)
  proc probeLocal() =
    localFound = not services.daemon.localFound.isNil and services.daemon.localFound()
    gtk_label_set_text(localState, (if localFound: tr("A local FeedDaemon was found.") else: tr("No local FeedDaemon found.")).cstring)
    gtk_widget_set_sensitive(useLocal, if localFound: TrueC else: FalseC)
    if not localFound: gtk_check_button_set_active(useLocal, FalseC)
  probeLocal()
  let searchAgain = gtk_button_new_with_label(tr("Search again").cstring)
  onClicked(searchAgain, probeLocal)
  let localBox = hbox(8)
  gtk_box_append(localBox, localState)
  gtk_box_append(localBox, searchAgain)
  daemonForm.addWide(localBox)
  daemonForm.addWide(useLocal)
  daemonForm.addWide(newHelp(tr("The daemon fetches the feeds for all programs; the board only reads the result.")))
  daemonForm.addWide(useRemote)
  onToggled(useLocal, proc () = (if isActive(useLocal): gtk_check_button_set_active(useRemote, FalseC)))
  onToggled(useRemote, proc () = (if isActive(useRemote): gtk_check_button_set_active(useLocal, FalseC)))
  daemonForm.addRow(tr("Address"), daemonUrl, tr("e.g. http://server:8765 – over the internet use https or a VPN/SSH tunnel."))
  let tokenToggle = gtk_button_new_with_label(tr("Show").cstring)
  var tokenShown = false
  onClicked(tokenToggle, proc () =
    tokenShown = not tokenShown
    gtk_entry_set_visibility(daemonToken, if tokenShown: TrueC else: FalseC)
    gtk_button_set_label(tokenToggle, (if tokenShown: tr("Hide") else: tr("Show")).cstring))
  let tokenBox = hbox(6)
  gtk_box_append(tokenBox, daemonToken)
  gtk_box_append(tokenBox, tokenToggle)
  daemonForm.addRow(tr("Token"), tokenBox, tr("Created on the server with: feeddaemon token create newsboard"))
  daemonForm.addWide(insecure)
  proc daemonChoice(): DaemonChoice =
    ## What the tab currently says. A section that is not shown cannot be on.
    DaemonChoice(useLocal: isActive(useLocal) and localFound, useRemote: isActive(useRemote), insecure: isActive(insecure),
                 url: textOf(daemonUrl).strip(), token: textOf(daemonToken).strip())
  let daemonTest = gtk_button_new_with_label(tr("Test connection").cstring)
  gtk_widget_set_halign(daemonTest, GtkAlignStart)
  onClicked(daemonTest, proc () =
    gtk_label_set_text(testResult, "")
    setStatus(tr("Testing …"))
    gActions.add proc () =
      let choice = daemonChoice()
      if choice.url.len == 0 or services.daemon.testRemote.isNil:
        gtk_label_set_text(testResult, ("✗ " & tr("Enter the address of the external FeedDaemon.")).cstring)
        setStatus(""); return
      let reason = services.daemon.testRemote(normalizeDaemonUrl(choice.url), choice.token, choice.insecure)
      gtk_label_set_text(testResult, (if reason.len == 0: "✓ " & tr("Connection ok.") else: "✗ " & trf("Connection failed: {0}", reason)).cstring)
      setStatus("")
    proc later(data: pointer): gboolean {.cdecl.} =
      gActions[cast[int](data)]()
      FalseC
    discard g_idle_add(later, cast[pointer](gActions.high)))
  daemonForm.addWide(daemonTest)
  daemonForm.addWide(testResult)
  discard gtk_notebook_append_page(notebook, daemonForm.grid, gtk_label_new(tr("FeedDaemon").cstring))

  # -- footer --------------------------------------------------------------------------------------
  gtk_box_append(content, status)
  let footer = hbox(8)
  let advanced = gtk_button_new_with_label(tr("Advanced settings…").cstring)
  onClicked(advanced, proc () =
    showAdvancedDialog(window, currentSettings(), services, proc (updated: AiSettings) =
      draft.baseUrl = updated.baseUrl
      draft.reasoning = updated.reasoning
      draft.maxAgeHours = updated.maxAgeHours
      draft.maxBatch = updated.maxBatch
      draft.snippetChars = updated.snippetChars
      gtk_drop_down_set_selected(provider, providerIndexFor(draft.baseUrl).cuint)))
  let debug = gtk_button_new_with_label("Debug")
  onClicked(debug, proc () = (if not services.getDebug.isNil: showDebugDialog(window, services.getDebug())))
  gtk_box_append(footer, advanced)
  gtk_box_append(footer, debug)
  let footerSpace = gtk_label_new("")
  gtk_widget_set_hexpand(footerSpace, TrueC)
  gtk_box_append(footer, footerSpace)
  let cancel = gtk_button_new_with_label(tr("Cancel").cstring)
  let ok = gtk_button_new_with_label("OK")
  gtk_widget_add_css_class(ok, "suggested-action")
  gtk_box_append(footer, cancel)
  gtk_box_append(footer, ok)
  gtk_box_append(content, footer)
  onClicked(cancel, proc () = gtk_window_destroy(window))
  onClicked(ok, proc () =
    let feeds = cleanFeeds(feedDefs())
    if feeds.len == 0:
      setStatus(tr("At least one valid feed is needed (tab “Feeds”)."))
    else:
      if not services.onSave.isNil: services.onSave(currentSettings())
      if not services.daemon.onSave.isNil: services.daemon.onSave(daemonChoice())
      if feeds != services.feeds and not services.onSaveFeeds.isNil: services.onSaveFeeds(feeds)
      gtk_window_destroy(window))
  gtk_window_set_child(window, content)
  proc closed(widget: pointer, data: pointer) {.cdecl.} = gSettingsOpen = false
  connect(window, "destroy", closed)
  gtk_window_present(window)
