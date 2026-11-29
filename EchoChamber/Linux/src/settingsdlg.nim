## The settings window (GTK 4): Feeds, AI (provider, token, model) and FeedDaemon, the same three tabs as the drawn window
## of the Windows version. It edits a copy (`app.nativeSettingsLoad`) and hands it back with OK
## (`app.nativeSettingsApply`); Cancel, Esc or closing the window drops the changes.
import std/[strutils, tables]
import gtk4, gtkextra
import config, aiclient, feedlist, feedcheck, daemonlink, app

type FeedRow = ref object
  box, enabled, name, url, delete: pointer
  cfg: FeedCfg

var
  dlg, notebook, feedBox, newUrl, feedMsg, okButton: pointer
  addButton: pointer
  rows: seq[FeedRow]
  cur: NativeSettings                       # the edited copy
  checking = false
  # AI tab
  providerDrop, keyEntry, keyShow, modelDrop, aiTest, aiMsg, aiNote: pointer
  modelNames: seq[string]
  switching = false                         # widgets are being filled: ignore their change signals
  # daemon tab
  daemonInfo, daemonLocal, daemonRemote, daemonUrl, daemonToken, daemonShow, daemonInsecure, daemonTest, daemonMsg: pointer
  daemonTesting = false

proc setMessage(label: pointer, text: string, kind = "") =
  ## kind: "" plain, "error" red, "success" green (Adwaita style classes)
  gtk_label_set_text(label, text.cstring)
  gtk_widget_remove_css_class(label, "error")
  gtk_widget_remove_css_class(label, "success")
  if kind.len > 0: gtk_widget_add_css_class(label, kind.cstring)

proc text(entry: pointer): string =
  let caption = gtk_editable_get_text(entry)
  if caption != nil: $caption else: ""

proc label(caption: string): pointer =
  result = gtk_label_new(caption.cstring)
  gtk_label_set_xalign(result, 0)

proc hint(caption: string): pointer =
  result = label(caption)
  gtk_label_set_wrap(result, TrueC)
  gtk_widget_add_css_class(result, "dim-label")

proc page(spacing = 10): pointer =
  result = gtk_box_new(GtkOrientationVertical, spacing.cint)
  gtk_widget_set_margin_start(result, 16)
  gtk_widget_set_margin_end(result, 16)
  gtk_widget_set_margin_top(result, 16)
  gtk_widget_set_margin_bottom(result, 16)

proc rowOf(children: varargs[pointer]): pointer =
  result = gtk_box_new(GtkOrientationHorizontal, 8)
  for child in children: gtk_box_append(result, child)

proc stringList(items: seq[string]): pointer =
  var arr = newSeq[cstring](items.len + 1)
  for i, item in items: arr[i] = item.cstring
  gtk_string_list_new(addr arr[0])

# ---- Feeds tab ----------------------------------------------------------------------------------
proc harvest() =
  ## Copies what the entries show back into `rows`.
  for row in rows:
    row.cfg.enabled = gtk_check_button_get_active(row.enabled) != 0
    row.cfg.name = text(row.name)
    row.cfg.url = text(row.url)

proc feedsFromRows(): seq[FeedCfg] =
  harvest()
  for row in rows: result.add row.cfg

proc rebuildFeeds(list: seq[FeedCfg])

proc deleteClicked(button: pointer, data: pointer) {.cdecl.} =
  discard button
  let doomed = cast[FeedRow](data)
  harvest()
  var kept: seq[FeedCfg]
  for row in rows:
    if row != doomed: kept.add row.cfg
  rebuildFeeds(kept)

proc rebuildFeeds(list: seq[FeedCfg]) =
  var child = gtk_widget_get_first_child(feedBox)
  while child != nil:
    let next = gtk_widget_get_next_sibling(child)
    gtk_box_remove(feedBox, child)
    child = next
  for row in rows: GC_unref(row)
  rows.setLen 0
  for cfg in list:
    let row = FeedRow(cfg: cfg)
    GC_ref(row)
    row.enabled = gtk_check_button_new_with_label("")
    gtk_check_button_set_active(row.enabled, if cfg.enabled: TrueC else: FalseC)
    row.name = gtk_entry_new()
    gtk_editable_set_text(row.name, cfg.name.cstring)
    gtk_entry_set_placeholder_text(row.name, "Name")
    gtk_widget_set_size_request(row.name, 150, -1)
    row.url = gtk_entry_new()
    gtk_editable_set_text(row.url, cfg.url.cstring)
    gtk_widget_set_hexpand(row.url, TrueC)
    row.delete = gtk_button_new_with_label("✕")
    gtk_widget_set_tooltip_text(row.delete, "Remove this feed")
    connect(row.delete, "clicked", deleteClicked, cast[pointer](row))
    row.box = rowOf(row.enabled, row.name, row.url, row.delete)
    gtk_box_append(feedBox, row.box)
    rows.add row
  if list.len == 0: gtk_box_append(feedBox, label("No feeds: at least one is needed."))

proc addClicked(button: pointer, data: pointer) {.cdecl.} =
  discard button; discard data
  let url = text(newUrl).strip()
  if url.len == 0 or checking: return
  let before = cleanFeeds(feedsFromRows()).len
  var candidate = feedsFromRows()
  candidate.add FeedCfg(url: url, enabled: true)
  if cleanFeeds(candidate).len <= before:
    setMessage(feedMsg, "Not a valid http(s) address, or the feed is already in the list.", "error")
    return
  checking = true
  gtk_widget_set_sensitive(addButton, FalseC)
  setMessage(feedMsg, "Checking feed…")
  startFeedCheck(url)

proc feedChecked(row: FeedCheckResult) =
  checking = false
  if dlg == nil: return
  gtk_widget_set_sensitive(addButton, TrueC)
  let problem = feedCheckMessage(row.status)
  if problem.len > 0:
    setMessage(feedMsg, problem, "error")
    return
  var list = feedsFromRows()
  let before = cleanFeeds(list).len
  list.add FeedCfg(url: row.url, name: row.title.splitWhitespace().join(" "), enabled: true)
  let cleaned = cleanFeeds(list)
  if cleaned.len <= before:
    setMessage(feedMsg, "Not a valid http(s) address, or the feed is already in the list.", "error")
    return
  list = feedsFromRows()
  list.insert(cleaned[^1], 0)             # on top: visible at once
  rebuildFeeds(list)
  gtk_editable_set_text(newUrl, "")
  setMessage(feedMsg, "Feed found (" & cleaned[^1].name & "), applies with OK.", "success")

proc buildFeedsTab(): pointer =
  result = page()
  gtk_box_append(result, label("Feeds"))
  feedBox = gtk_box_new(GtkOrientationVertical, 6)
  let scroll = gtk_scrolled_window_new()
  gtk_scrolled_window_set_child(scroll, feedBox)
  gtk_widget_set_vexpand(scroll, TrueC)
  gtk_scrolled_window_set_min_content_height(scroll, 260)
  gtk_box_append(result, scroll)
  newUrl = gtk_entry_new()
  gtk_widget_set_hexpand(newUrl, TrueC)
  gtk_entry_set_placeholder_text(newUrl, "https://…  address of an RSS/Atom feed")
  addButton = gtk_button_new_with_label("Add")
  connect(addButton, "clicked", addClicked)
  connect(newUrl, "activate", addClicked)
  gtk_box_append(result, rowOf(newUrl, addButton))
  feedMsg = label("Checked when added. Changes apply with OK.")
  gtk_widget_add_css_class(feedMsg, "dim-label")
  gtk_box_append(result, feedMsg)
  rebuildFeeds(cur.feeds)

# ---- AI tab -------------------------------------------------------------------------------------
proc currentProvider(): AiProvider = aiProviders[providerIndex(cur.ai.provider)]

proc storeKey() =
  ## The token entry belongs to the provider shown: keep it in the copy before switching.
  let id = cur.ai.provider
  let key = text(keyEntry).strip()
  if aiProviders[providerIndex(id)].keyEnv.len == 0: return
  if key.len == 0: cur.ai.keys.del id else: cur.ai.keys[id] = key

proc showProvider() =
  ## Fills the widgets of the AI tab for `cur.ai.provider`.
  switching = true
  let provider = currentProvider()
  let hasApi = provider.modelsUrl.len > 0
  gtk_widget_set_sensitive(keyEntry, if provider.keyEnv.len > 0: TrueC else: FalseC)
  gtk_widget_set_sensitive(keyShow, if provider.keyEnv.len > 0: TrueC else: FalseC)
  gtk_widget_set_sensitive(modelDrop, if hasApi: TrueC else: FalseC)
  gtk_widget_set_sensitive(aiTest, if hasApi: TrueC else: FalseC)
  gtk_editable_set_text(keyEntry, cur.ai.keys.getOrDefault(provider.id).cstring)
  gtk_entry_set_placeholder_text(keyEntry, (if provider.keyEnv.len > 0: "paste your key here (or set " & provider.keyEnv & ")" else: "no token needed").cstring)
  gtk_label_set_text(aiNote, provider.note.cstring)
  modelNames = nativeModels(provider.id)
  let pick = cur.ai.picks.getOrDefault(provider.id)
  if pick.len > 0 and pick notin modelNames: modelNames.insert(pick, 0)
  gtk_drop_down_set_model(modelDrop, stringList(modelNames))
  if pick.len > 0: gtk_drop_down_set_selected(modelDrop, modelNames.find(pick).cuint)
  switching = false

proc providerChanged(obj, pspec, data: pointer) {.cdecl.} =
  discard obj; discard pspec; discard data
  if switching: return
  storeKey()
  let i = gtk_drop_down_get_selected(providerDrop).int
  if i < 0 or i >= aiProviders.len: return
  cur.ai.provider = aiProviders[i].id
  setMessage(aiMsg, "")
  showProvider()

proc modelChanged(obj, pspec, data: pointer) {.cdecl.} =
  discard obj; discard pspec; discard data
  if switching: return
  let i = gtk_drop_down_get_selected(modelDrop).int
  if i >= 0 and i < modelNames.len: cur.ai.picks[cur.ai.provider] = modelNames[i]

proc keyShowToggled(button, data: pointer) {.cdecl.} =
  discard data
  gtk_entry_set_visibility(keyEntry, gtk_check_button_get_active(keyShow))

proc modelsArrived(row: ModelsResult) =
  if dlg == nil: return
  gtk_widget_set_sensitive(aiTest, TrueC)
  setMessage(aiMsg, row.msg, if row.ok: "success" else: "error")
  if row.ok and row.provider == cur.ai.provider:
    if row.provider in cur.ai.picks and cur.ai.picks[row.provider] notin row.models:
      cur.ai.picks.del row.provider           # the chosen model no longer exists at the provider
    showProvider()

proc aiTestClicked(button, data: pointer) {.cdecl.} =
  discard button; discard data
  storeKey()
  let provider = currentProvider()
  let token = effectiveToken(provider, cur.ai.keys.getOrDefault(provider.id))
  if token.len == 0 and provider.keyEnv.len > 0:
    setMessage(aiMsg, "Enter an API token first", "error")
    return
  gtk_widget_set_sensitive(aiTest, FalseC)
  setMessage(aiMsg, "Testing…")
  startModelTest(provider.id, token)

proc buildAiTab(): pointer =
  result = page()
  gtk_box_append(result, label("AI provider"))
  var labels: seq[cstring]
  for provider in aiProviders: labels.add provider.label.cstring
  labels.add nil
  providerDrop = gtk_drop_down_new_from_strings(addr labels[0])
  gtk_drop_down_set_selected(providerDrop, providerIndex(cur.ai.provider).cuint)
  connect(providerDrop, "notify::selected", providerChanged)
  gtk_box_append(result, providerDrop)
  aiNote = hint("")
  gtk_box_append(result, aiNote)
  gtk_box_append(result, label("API token"))
  keyEntry = gtk_entry_new()
  gtk_widget_set_hexpand(keyEntry, TrueC)
  gtk_entry_set_visibility(keyEntry, FalseC)
  keyShow = gtk_check_button_new_with_label("show")
  connect(keyShow, "toggled", keyShowToggled)
  gtk_box_append(result, rowOf(keyEntry, keyShow))
  gtk_box_append(result, label("Model"))
  modelDrop = gtk_drop_down_new_from_strings(nil)
  connect(modelDrop, "notify::selected", modelChanged)
  gtk_box_append(result, modelDrop)
  aiTest = gtk_button_new_with_label("Test connection")
  connect(aiTest, "clicked", aiTestClicked)
  aiMsg = label("")
  gtk_box_append(result, rowOf(aiTest, aiMsg))
  gtk_box_append(result, hint("Test connection loads the provider's model list. The token is stored in plain text in settings.json."))
  showProvider()

# ---- FeedDaemon tab -----------------------------------------------------------------------------
proc daemonToggled(button, data: pointer) {.cdecl.} =
  ## The two ways exclude each other.
  discard data
  if switching: return
  switching = true
  if button == daemonLocal and gtk_check_button_get_active(daemonLocal) != 0:
    gtk_check_button_set_active(daemonRemote, FalseC)
  elif button == daemonRemote and gtk_check_button_get_active(daemonRemote) != 0:
    gtk_check_button_set_active(daemonLocal, FalseC)
  switching = false

proc searchDaemon() =
  let found = localDaemonFound()
  cur.localFound = found
  gtk_label_set_text(daemonInfo, (if found: "A local FeedDaemon was found." else: "No local FeedDaemon found.").cstring)
  gtk_widget_set_sensitive(daemonLocal, if found: TrueC else: FalseC)

proc searchClicked(button, data: pointer) {.cdecl.} =
  discard button; discard data
  searchDaemon()

proc daemonShowToggled(button, data: pointer) {.cdecl.} =
  discard data
  gtk_entry_set_visibility(daemonToken, gtk_check_button_get_active(daemonShow))

proc daemonTested(reason: string) =
  daemonTesting = false
  if dlg == nil: return
  gtk_widget_set_sensitive(daemonTest, TrueC)
  if reason.len == 0: setMessage(daemonMsg, "Connection ok.", "success")
  else: setMessage(daemonMsg, "Connection failed: " & reason, "error")

proc daemonTestClicked(button, data: pointer) {.cdecl.} =
  discard data
  if daemonTesting: return
  if text(daemonUrl).strip().len == 0:
    setMessage(daemonMsg, "Enter the address of the external FeedDaemon.", "error")
    return
  daemonTesting = true
  gtk_widget_set_sensitive(daemonTest, FalseC)
  setMessage(daemonMsg, "Testing…")
  startDaemonTest(text(daemonUrl), text(daemonToken).strip(), gtk_check_button_get_active(daemonInsecure) != 0)

proc buildDaemonTab(): pointer =
  result = page()
  daemonInfo = label("")
  let again = gtk_button_new_with_label("Search again")
  connect(again, "clicked", searchClicked)
  gtk_widget_set_hexpand(daemonInfo, TrueC)
  gtk_box_append(result, rowOf(daemonInfo, again))
  daemonLocal = gtk_check_button_new_with_label("Use the local FeedDaemon")
  gtk_check_button_set_active(daemonLocal, if cur.useLocal: TrueC else: FalseC)
  connect(daemonLocal, "toggled", daemonToggled)
  gtk_box_append(result, daemonLocal)
  gtk_box_append(result, hint("It fetches the feeds for all programs; EchoChamber only reads the result."))
  daemonRemote = gtk_check_button_new_with_label("Connect to an external FeedDaemon")
  gtk_check_button_set_active(daemonRemote, if cur.useRemote: TrueC else: FalseC)
  connect(daemonRemote, "toggled", daemonToggled)
  gtk_box_append(result, daemonRemote)
  gtk_box_append(result, label("Address"))
  daemonUrl = gtk_entry_new()
  gtk_editable_set_text(daemonUrl, cur.url.cstring)
  gtk_entry_set_placeholder_text(daemonUrl, "http://server:8765")
  gtk_box_append(result, daemonUrl)
  gtk_box_append(result, hint("Over the internet use https or a VPN/SSH tunnel."))
  gtk_box_append(result, label("Token"))
  daemonToken = gtk_entry_new()
  gtk_widget_set_hexpand(daemonToken, TrueC)
  gtk_editable_set_text(daemonToken, cur.token.cstring)
  gtk_entry_set_visibility(daemonToken, FalseC)
  daemonShow = gtk_check_button_new_with_label("show")
  connect(daemonShow, "toggled", daemonShowToggled)
  gtk_box_append(result, rowOf(daemonToken, daemonShow))
  gtk_box_append(result, hint("Created on the server with: feeddaemon token create echochamber"))
  daemonInsecure = gtk_check_button_new_with_label("Ignore certificate errors (self-signed https)")
  gtk_check_button_set_active(daemonInsecure, if cur.insecure: TrueC else: FalseC)
  gtk_box_append(result, daemonInsecure)
  daemonTest = gtk_button_new_with_label("Test connection")
  connect(daemonTest, "clicked", daemonTestClicked)
  daemonMsg = label("")
  gtk_box_append(result, rowOf(daemonTest, daemonMsg))
  searchDaemon()

# ---- window -------------------------------------------------------------------------------------
proc detach() =
  ## The window is gone: results of running checks are dropped.
  for row in rows: GC_unref(row)
  rows.setLen 0
  dlg = nil
  nativeOnModels = nil
  nativeOnFeedCheck = nil
  nativeOnDaemonTest = nil

proc closeDialog(cancelled: bool) =
  if dlg == nil: return
  let dialog = dlg
  if cancelled: nativeSettingsCancelled()
  detach()
  gtk_window_destroy(dialog)

proc closeRequested(win: pointer, data: pointer): gboolean {.cdecl.} =
  discard win; discard data
  nativeSettingsCancelled()
  detach()
  FalseC

proc cancelClicked(button, data: pointer) {.cdecl.} =
  discard button; discard data
  closeDialog(true)

proc okClicked(button, data: pointer) {.cdecl.} =
  discard data
  storeKey()
  let feeds = feedsFromRows()
  if cleanFeeds(feeds).len == 0:
    gtk_notebook_set_current_page(notebook, 0)
    setMessage(feedMsg, "At least one valid feed is needed.", "error")
    return
  cur.feeds = feeds
  cur.useLocal = gtk_check_button_get_active(daemonLocal) != 0
  cur.useRemote = gtk_check_button_get_active(daemonRemote) != 0
  cur.url = text(daemonUrl)
  cur.token = text(daemonToken).strip()
  cur.insecure = gtk_check_button_get_active(daemonInsecure) != 0
  let applied = cur
  closeDialog(false)
  nativeSettingsApply(applied)

proc openSettingsDialog*(parent: pointer) =
  if dlg != nil:
    gtk_window_present(dlg)
    return
  cur = nativeSettingsLoad()
  nativeOnModels = modelsArrived
  nativeOnFeedCheck = feedChecked
  nativeOnDaemonTest = daemonTested
  dlg = gtk_window_new()
  gtk_window_set_title(dlg, "EchoChamber – Settings")
  gtk_window_set_icon_name(dlg, "de.latz.echochamber")
  gtk_window_set_default_size(dlg, 720, 600)
  if parent != nil:
    gtk_window_set_transient_for(dlg, parent)
    gtk_window_set_modal(dlg, TrueC)
  notebook = gtk_notebook_new()
  gtk_widget_set_vexpand(notebook, TrueC)
  discard gtk_notebook_append_page(notebook, buildFeedsTab(), gtk_label_new("Feeds"))
  discard gtk_notebook_append_page(notebook, buildAiTab(), gtk_label_new("KI"))
  discard gtk_notebook_append_page(notebook, buildDaemonTab(), gtk_label_new("FeedDaemon"))

  okButton = gtk_button_new_with_label("OK")
  gtk_widget_add_css_class(okButton, "suggested-action")
  let cancel = gtk_button_new_with_label("Cancel")
  connect(okButton, "clicked", okClicked)
  connect(cancel, "clicked", cancelClicked)
  let buttons = gtk_box_new(GtkOrientationHorizontal, 8)
  gtk_widget_set_halign(buttons, GtkAlignEnd)
  gtk_widget_set_margin_end(buttons, 16)
  gtk_widget_set_margin_top(buttons, 8)
  gtk_widget_set_margin_bottom(buttons, 16)
  gtk_box_append(buttons, cancel)
  gtk_box_append(buttons, okButton)
  let box = gtk_box_new(GtkOrientationVertical, 0)
  gtk_box_append(box, notebook)
  gtk_box_append(box, buttons)
  gtk_window_set_child(dlg, box)
  gtk_window_set_default_widget(dlg, okButton)
  connect(dlg, "close-request", closeRequested)
  gtk_window_present(dlg)
