## The settings window (opened by the gear button): a small modal GTK 4 dialog for the AI integration, the counterpart of
## Windows/src/entitymesh/settingsdlg.nim. `showSettings` returns at once; OK / Cancel / closing the window call `done`.
import std/strutils
import gtk4, gtkextra
import entitymesh/[config, aitest, platform]

const InvalidPosition = 0xFFFFFFFF'u32           # GTK_INVALID_LIST_POSITION: nothing selected in a GtkDropDown

type Done = proc (ok: bool, cfg: AiCfg, feeds: seq[FeedCfg]) {.nimcall.}

var
  settingsParent*: pointer                       ## the main window: the dialog is transient for it
  dlg, providerDrop, endpointEntry, modelEntry, modelDrop, keyEntry, onCheck, testButton, resultLabel: pointer
  finished: Done
  keptFeeds: seq[FeedCfg]                        # the feed list is not editable in this window yet: handed back unchanged
  modelNames: seq[string]
  switching = false                              # widgets are being filled: ignore their change signals
  testThread: Thread[AiCfg]
  testBusy = false
  testMsg: string                                # written by the test thread before it posts testDone
  testModels: seq[string]
  testProvider: string

const providerLabels = ["Anthropic (Claude)", "OpenAI-compatible", "Google Gemini", "Mistral"]

proc text(entry: pointer): string =
  let caption = gtk_editable_get_text(entry)
  if caption != nil: $caption else: ""

proc label(text: string): pointer =
  result = gtk_label_new(text.cstring)
  gtk_label_set_xalign(result, 0)

proc setMessage(text: string) =
  gtk_label_set_text(resultLabel, text.cstring)
  gtk_widget_remove_css_class(resultLabel, "error")
  gtk_widget_remove_css_class(resultLabel, "success")
  if text.startsWith("OK"): gtk_widget_add_css_class(resultLabel, "success")
  elif text.startsWith("Failed"): gtk_widget_add_css_class(resultLabel, "error")

proc providerOf(): string = AiProviders[min(AiProviders.high, int(gtk_drop_down_get_selected(providerDrop)))]

proc currentCfg(): AiCfg =
  AiCfg(enabled: gtk_check_button_get_active(onCheck) != 0, provider: providerOf(), endpoint: text(endpointEntry).strip(),
        model: text(modelEntry).strip(), apiKey: text(keyEntry).strip())

proc fillModels(models: seq[string]) =
  ## The drop-down next to the model entry lists what the last connection test found; picking one fills the entry.
  switching = true
  modelNames = models
  var arr = newSeq[cstring](models.len + 1)
  for i, model in models: arr[i] = model.cstring
  let list = gtk_string_list_new(addr arr[0])
  gtk_drop_down_set_model(modelDrop, list)
  gtk_drop_down_set_selected(modelDrop, InvalidPosition.cuint)
  gtk_widget_set_sensitive(modelDrop, if models.len > 0: TrueC else: FalseC)
  switching = false

# ---- connection test -------------------------------------------------------------------------------------------------
proc testDone(data: pointer): gboolean {.cdecl.} =
  ## UI thread: the test thread has finished.
  discard data
  joinThread(testThread)
  testBusy = false
  if testModels.len > 0: saveAiModels(testProvider, testModels)        # remembered for the next time the dialog opens
  if dlg == nil: return FalseC
  setMessage(testMsg)
  if testModels.len > 0 and providerOf() == testProvider: fillModels(testModels)
  gtk_button_set_label(testButton, "Test connection")
  gtk_widget_set_sensitive(testButton, TrueC)
  FalseC

proc testMain(config: AiCfg) {.thread.} =
  {.cast(gcsafe).}:
    (testMsg, testModels) = testConnection(config)
    discard g_idle_add(testDone, nil)

proc testClicked(button, data: pointer) {.cdecl.} =
  discard data
  if testBusy: return
  testBusy = true
  testProvider = providerOf()
  gtk_widget_set_sensitive(testButton, FalseC)
  gtk_button_set_label(testButton, "Testing…")
  setMessage("")
  createThread(testThread, testMain, currentCfg())

# ---- widgets ---------------------------------------------------------------------------------------------------------
proc providerChanged(drop, pspec, data: pointer) {.cdecl.} =
  discard drop; discard pspec; discard data
  if switching or dlg == nil: return
  # a provider switch swaps the endpoint only while it still holds the other one's default
  let provider = providerOf()
  let endpoint = text(endpointEntry).strip()
  var epDefault = endpoint.len == 0
  for providerKind in AiProviders:
    if endpoint == aiDefaultEndpoint(providerKind): epDefault = true
  if epDefault: gtk_editable_set_text(endpointEntry, aiDefaultEndpoint(provider).cstring)
  gtk_editable_set_text(modelEntry, "")                      # a model of the other provider is of no use
  fillModels(loadAiModels(provider))
  setMessage("")

proc modelPicked(drop, pspec, data: pointer) {.cdecl.} =
  discard pspec; discard data
  if switching or dlg == nil: return
  let i = gtk_drop_down_get_selected(modelDrop)
  if i != InvalidPosition and int(i) < modelNames.len: gtk_editable_set_text(modelEntry, modelNames[int(i)].cstring)

proc priceClicked(button, data: pointer) {.cdecl.} =
  discard button; discard data
  openUrl(aiPricingUrl(providerOf()))

proc closeDialog(ok: bool) =
  if dlg == nil: return
  var cfg = currentCfg()
  if cfg.endpoint.len == 0: cfg.endpoint = aiDefaultEndpoint(cfg.provider)
  let dialog = dlg
  let callback = finished
  dlg = nil
  finished = nil
  gtk_window_destroy(dialog)
  if callback != nil: callback(ok, cfg, keptFeeds)

proc okClicked(button, data: pointer) {.cdecl.} =
  discard button; discard data
  closeDialog(true)
proc cancelClicked(button, data: pointer) {.cdecl.} =
  discard button; discard data
  closeDialog(false)

proc closeRequested(win, data: pointer): gboolean {.cdecl.} =
  discard win; discard data
  closeDialog(false)
  TrueC                                                      # the window is destroyed by closeDialog

proc showSettings*(cur: AiCfg, feeds: seq[FeedCfg], done: Done) =
  ## Non-blocking. `done(true, cfg, feeds)` after OK, `done(false, cur, feeds)` otherwise.
  if dlg != nil:
    gtk_window_present(dlg)
    return
  finished = done
  keptFeeds = feeds
  dlg = gtk_window_new()
  gtk_window_set_title(dlg, "EntityMesh – Settings: AI")
  gtk_window_set_icon_name(dlg, "de.latz.entitymesh")
  gtk_window_set_resizable(dlg, FalseC)
  if settingsParent != nil:
    gtk_window_set_transient_for(dlg, settingsParent)
    gtk_window_set_modal(dlg, TrueC)

  let grid = gtk_grid_new()
  gtk_grid_set_row_spacing(grid, 10)
  gtk_grid_set_column_spacing(grid, 12)
  gtk_widget_set_margin_start(grid, 16)
  gtk_widget_set_margin_end(grid, 16)
  gtk_widget_set_margin_top(grid, 16)
  gtk_widget_set_margin_bottom(grid, 8)

  var labels = newSeq[cstring](providerLabels.len + 1)
  for i, provider in providerLabels: labels[i] = provider.cstring
  providerDrop = gtk_drop_down_new_from_strings(addr labels[0])
  gtk_drop_down_set_selected(providerDrop, cuint(max(0, AiProviders.find(cur.provider))))
  gtk_widget_set_hexpand(providerDrop, TrueC)
  endpointEntry = gtk_entry_new()
  gtk_editable_set_text(endpointEntry, cur.endpoint.cstring)
  gtk_widget_set_hexpand(endpointEntry, TrueC)
  gtk_widget_set_size_request(endpointEntry, 330, -1)
  modelEntry = gtk_entry_new()
  gtk_editable_set_text(modelEntry, cur.model.cstring)
  gtk_widget_set_hexpand(modelEntry, TrueC)
  var noModels: array[1, cstring]
  modelDrop = gtk_drop_down_new_from_strings(addr noModels[0])
  gtk_widget_set_tooltip_text(modelDrop, "Models found by the last connection test")
  let price = gtk_button_new_with_label("i")
  gtk_widget_set_tooltip_text(price, "Open the provider's price list")
  keyEntry = gtk_entry_new()
  gtk_entry_set_visibility(keyEntry, FalseC)
  gtk_editable_set_text(keyEntry, cur.apiKey.cstring)
  gtk_widget_set_hexpand(keyEntry, TrueC)
  onCheck = gtk_check_button_new_with_label("Use AI to rate entities")
  gtk_check_button_set_active(onCheck, if cur.enabled: TrueC else: FalseC)
  resultLabel = label("")
  gtk_label_set_wrap(resultLabel, TrueC)
  gtk_label_set_max_width_chars(resultLabel, 52)
  let note = label("The key is stored in plain text in settings.json (readable by this user only).")
  gtk_label_set_wrap(note, TrueC)
  gtk_label_set_max_width_chars(note, 52)
  gtk_widget_add_css_class(note, "dim-label")

  let modelRow = gtk_box_new(GtkOrientationHorizontal, 6)
  gtk_box_append(modelRow, modelEntry)
  gtk_box_append(modelRow, modelDrop)
  gtk_box_append(modelRow, price)
  gtk_grid_attach(grid, label("Provider"), 0, 0, 1, 1)
  gtk_grid_attach(grid, providerDrop, 1, 0, 1, 1)
  gtk_grid_attach(grid, label("Endpoint"), 0, 1, 1, 1)
  gtk_grid_attach(grid, endpointEntry, 1, 1, 1, 1)
  gtk_grid_attach(grid, label("Model"), 0, 2, 1, 1)
  gtk_grid_attach(grid, modelRow, 1, 2, 1, 1)
  gtk_grid_attach(grid, label("API key"), 0, 3, 1, 1)
  gtk_grid_attach(grid, keyEntry, 1, 3, 1, 1)
  gtk_grid_attach(grid, onCheck, 1, 4, 1, 1)
  gtk_grid_attach(grid, resultLabel, 1, 5, 1, 1)
  gtk_grid_attach(grid, note, 0, 6, 2, 1)

  testButton = gtk_button_new_with_label("Test connection")
  let cancel = gtk_button_new_with_label("Cancel")
  let ok = gtk_button_new_with_label("OK")
  gtk_widget_add_css_class(ok, "suggested-action")
  let buttons = gtk_box_new(GtkOrientationHorizontal, 8)
  gtk_widget_set_margin_start(buttons, 16)
  gtk_widget_set_margin_end(buttons, 16)
  gtk_widget_set_margin_top(buttons, 8)
  gtk_widget_set_margin_bottom(buttons, 16)
  let spacer = gtk_label_new("")
  gtk_widget_set_hexpand(spacer, TrueC)
  gtk_box_append(buttons, testButton)
  gtk_box_append(buttons, spacer)
  gtk_box_append(buttons, cancel)
  gtk_box_append(buttons, ok)
  let box = gtk_box_new(GtkOrientationVertical, 0)
  gtk_box_append(box, grid)
  gtk_box_append(box, buttons)
  gtk_window_set_child(dlg, box)
  gtk_window_set_default_widget(dlg, ok)

  fillModels(loadAiModels(cur.provider))
  connect(providerDrop, "notify::selected", providerChanged)
  connect(modelDrop, "notify::selected", modelPicked)
  connect(price, "clicked", priceClicked)
  connect(testButton, "clicked", testClicked)
  connect(ok, "clicked", okClicked)
  connect(cancel, "clicked", cancelClicked)
  connect(dlg, "close-request", closeRequested)
  gtk_window_present(dlg)
