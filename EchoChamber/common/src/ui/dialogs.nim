## Hamburger button (top left) with its dropdown (Settings, About, Quit) and the two modal windows
## (settings: feeds, AI provider and model, FeedDaemon; about) plus the debug window. `include`d into app.nim after panels.nim.
## With `nativeSettings` (Linux) the settings window is the platform's own dialog; it works on the same state through the
## `native*` procs at the end of this file. Changes are applied with OK only.

const menuBtn = 28'f32

type DaemonDraft = object
  useLocal, useRemote, insecure: bool
  url, token: string

proc curProviderOf(id: string): AiProvider = aiProviders[providerIndex(id)]

const settingsTabs = ["Feeds", "KI", "FeedDaemon"]      ## one entry per tab of the settings window; add the name here and a branch in drawSettings

var
  ai: AiSettings
  aiSaved: AiSettings                      ## state when the settings window was opened (Cancel returns to it)
  settingsTab = 0
  feedRows: seq[FeedCfg]                   ## the feed list being edited (applies with OK)
  feedsSaved: seq[FeedCfg]                 ## the list when the settings window was opened
  feedScroll = 0'f32
  feedMax = 0'f32
  feedMsg = ""
  feedMsgErr = false
  feedBusy = false                         ## an address is being checked
  daemonDraft: DaemonDraft                 ## the FeedDaemon tab's choice being edited (applies with OK)
  daemonOrig: DaemonDraft
  daemonFound = false                      ## a local feeddaemon answered when the window opened / on "Search again"
  daemonTokenShown = false
  daemonMsg = ""
  daemonOk = false
  daemonTesting = false
  newUrl = ""

var
  usageLog: seq[UsageEntry]
  debugScroll = 0'f32                      ## debug window: scroll offset of the per-publisher list
  debugMax = 0'f32

var
  titleBusy = false
  titleFailed = false       ## a run failed: no further runs until the settings are confirmed again
  titleMsg = ""

proc drawUsage() =
  ## Header line: which AI is set up and how many tokens it has used so far.
  let cur = curProviderOf(ai.provider)
  let line =
    if ai.provider == "off": "AI: off (offline rules)"
    else:
      let m = ai.picks.getOrDefault(ai.provider)
      let t = usageLog.totals(ai.provider, m)
      "AI: " & cur.label.split(" (")[0] & "  ·  " & (if m.len > 0: m else: "no model chosen") &
        "  ·  in " & fmtTokens(t.inTokens) & "  ·  out " & fmtTokens(t.outTokens) & " tokens"
  text(line, fAxisR, rect(winW - marginX - sortW - 20 - 520, 16, 520, 16), theme.dim)
  if titleMsg.len > 0:
    text(titleMsg, fAxisR, rect(winW - marginX - 520, 54, 520, 16), if titleFailed: theme.sceptic else: theme.faint)

proc menuRect(): Box = rect(10, 10, menuBtn, menuBtn)

const
  dropRows = 7                ## visible rows of the model dropdown
  fToken = 0                  ## field ids: the API token, the address to add, name / address of feed row i
  fNewUrl = 1
  fDaemonUrl = 2              ## address / token of the external feeddaemon
  fDaemonToken = 3
  fNameBase = 1000
  fUrlBase = 2000

var
  modelLists: Table[string, seq[string]]   ## provider id -> models fetched by "Test connection" (not persisted)
  focusField = -1                          ## the text field that takes typed characters (-1 = none), see fToken ...
  keyShown = false                         ## token in clear text instead of dots
  dropOpen = false
  dropScroll = 0                           ## first visible row of the dropdown
  testing = false
  testMsg = ""
  testOk = false

proc curProvider(): AiProvider = aiProviders[providerIndex(ai.provider)]
proc curKey(): string = ai.keys.getOrDefault(ai.provider)
proc curModel(): string = ai.picks.getOrDefault(ai.provider)
proc modelChoices(): seq[string] = modelLists.getOrDefault(ai.provider)

proc getField(id: int): string =
  if id == fToken: ai.keys.getOrDefault(ai.provider)
  elif id == fNewUrl: newUrl
  elif id == fDaemonUrl: daemonDraft.url
  elif id == fDaemonToken: daemonDraft.token
  elif id >= fUrlBase and id - fUrlBase < feedRows.len: feedRows[id - fUrlBase].url
  elif id >= fNameBase and id - fNameBase < feedRows.len: feedRows[id - fNameBase].name
  else: ""

proc setField(id: int, v: string) =
  if id == fToken:
    if v.len == 0: ai.keys.del ai.provider else: ai.keys[ai.provider] = v
  elif id == fNewUrl: newUrl = v
  elif id == fDaemonUrl: daemonDraft.url = v
  elif id == fDaemonToken: daemonDraft.token = v
  elif id >= fUrlBase and id - fUrlBase < feedRows.len: feedRows[id - fUrlBase].url = v
  elif id >= fNameBase and id - fNameBase < feedRows.len: feedRows[id - fNameBase].name = v

proc chooseProvider(i: int) =
  if i < 0 or i >= aiProviders.len or aiProviders[i].id == ai.provider: return
  ai.provider = aiProviders[i].id
  dropOpen = false
  focusField = -1
  testMsg = ""

proc chooseModel(i: int) =
  let ms = modelChoices()
  if i < 0 or i >= ms.len: return
  ai.picks[ai.provider] = ms[i]
  dropOpen = false

proc typeText(str: string) =
  ## Appends to the focused field. The token ends up in an HTTP header: ASCII without blanks. Addresses: no blanks either.
  ## Feed names take any printable character.
  let id = focusField
  if id < 0: return
  var add = ""
  for rn in str.runes:
    let c = int(rn)
    if c < 32 or c == 127: continue
    if c == 32 and (id < fNameBase or id >= fUrlBase): continue
    if (id == fToken or id == fDaemonToken) and c > 126: continue
    add.add rn.toUTF8
  if add.len > 0: setField(id, getField(id) & add)

proc backspaceField() =
  let v = getField(focusField)
  if v.len == 0: return
  setField(focusField, v[0 ..< v.runeOffset(v.runeLen - 1)])

proc pasteText(t: string) =
  ## Ctrl+V into the focused field: line breaks and runs of blanks are dropped (names keep single blanks).
  typeText(strutils.splitWhitespace(t).join(if focusField >= fNameBase and focusField < fUrlBase: " " else: ""))

proc startTest() =
  if testing: return
  var token = curKey()
  let env = curProvider().keyEnv
  if token.len == 0 and env.len > 0: token = getEnv(env)
  if token.len == 0 and env.len > 0:
    testOk = false
    testMsg = "Enter an API token first"
    return
  testing = true
  testMsg = "Testing…"
  startModelTest(ai.provider, token)

proc testFinished() =
  let r = finishModelTest()
  testing = false
  testOk = r.ok
  testMsg = r.msg
  if r.ok:
    modelLists[r.provider] = r.models
    dropScroll = 0
    if dialog == dlgSettings and r.provider in ai.picks and ai.picks[r.provider] notin r.models:
      ai.picks.del r.provider           # the chosen model no longer exists at the provider
  if nativeOnModels != nil: nativeOnModels(r)

# ---- story titles by the AI ---------------------------------------------------------------------------------
const
  titleStories = 40         ## only the first stories of the current list are named ...
  titleBatch = 15           ## ... and at most this many per run (the next run follows when it is done)

proc maybeStartTitles() =
  if titleBusy or titleFailed or ai.provider == "off": return
  let model = curModel()
  if model.len == 0: return
  var token = curKey()
  let env = curProvider().keyEnv
  if token.len == 0 and env.len > 0: token = getEnv(env)
  if token.len == 0 and env.len > 0: return
  var jobs: seq[TitleJob]
  var seen = 0
  for r in rows:
    if r.ci < 0: continue
    inc seen
    if seen > titleStories or jobs.len >= titleBatch: break
    if r.key in storyTitles: continue
    var hs: seq[string]
    let n = r.members.len
    let take = min(n, 8)
    for k in 0 ..< take:                       # members are sorted by tone: spread the pick over the whole range
      let i = if take == 1: 0 else: k * (n - 1) div (take - 1)
      let m = int(r.members[i])
      if m < pts.len and pts[m].title notin hs: hs.add pts[m].title
    if hs.len >= 2: jobs.add TitleJob(key: r.key, headlines: hs)
  if jobs.len == 0: return
  titleBusy = true
  titleMsg = "Naming " & $jobs.len & " stories…"
  startTitles(ai.provider, model, token, jobs)

proc onTitlesReady() =
  var changed = false
  while true:
    let (ok, r) = pollTitle()
    if not ok: break
    if r.last:
      finishTitles()
      titleBusy = false
      if r.ok: titleMsg = ""
      else:
        titleFailed = true
        titleMsg = r.err
      continue
    storyTitles[r.key] = r.title
    usageLog.addUsage(r.provider, r.model, r.inTokens, r.outTokens)
    changed = true
  if changed:
    saveTitles(storyTitles)
    rebuildRows()
  if not titleBusy: maybeStartTitles()

proc openSettingsDraft() =
  ## The state a settings window edits (the drawn one and the platform's own): copies of what is stored.
  aiSaved = ai
  let cfg = loadSettings()
  daemonDraft = DaemonDraft(useLocal: cfg.useDaemon and not cfg.daemonRemote, useRemote: cfg.daemonRemote,
                            insecure: cfg.daemonInsecure, url: cfg.daemonUrl, token: cfg.daemonToken)
  daemonOrig = daemonDraft
  daemonFound = localDaemonFound()
  daemonTokenShown = false
  daemonMsg = ""
  feedRows = loadFeeds()
  feedsSaved = feedRows
  feedScroll = 0
  feedMsg = ""
  newUrl = ""
  settingsTab = 0
  focusField = -1
  dropOpen = false

proc pickMenuItem(i: int) =
  menuOpen = false
  case i
  of 0:
    if nativeSettings:
      openSettings()
    else:
      dialog = dlgSettings
      openSettingsDraft()
  of 1: dialog = dlgAbout
  of 2:
    dialog = dlgDebug
    debugScroll = 0
  else: requestQuit()

proc commitSettings(feeds: seq[FeedCfg], draft: DaemonDraft) =
  ## OK: store what was changed in the settings window (`ai` already holds the AI part) and tell the worker.
  saveAi(ai)
  if feeds != feedsSaved:
    saveFeeds(feeds)
    sendCmd(Cmd(kind: ckApplyFeeds))
  block daemon:                          # the FeedDaemon tab
    let url = normalizeDaemonUrl(draft.url)
    let token = draft.token.strip()
    let useRemote = draft.useRemote and url.len > 0
    let useLocal = draft.useLocal and not useRemote
    saveDaemon(useLocal, useRemote, url, token, draft.insecure)
    let changed = useRemote != daemonOrig.useRemote or useLocal != daemonOrig.useLocal or
                  (useRemote and (url != daemonOrig.url or token != daemonOrig.token or
                                  draft.insecure != daemonOrig.insecure))
    if changed: sendCmd(Cmd(kind: ckApplyDaemon))
  titleFailed = false
  titleMsg = ""
  maybeStartTitles()

proc applySettings() =
  ## OK of the drawn window.
  if dialog == dlgSettings:
    let feeds = cleanFeeds(feedRows)
    if feeds.len == 0:
      settingsTab = 0
      feedMsg = "At least one valid feed is needed."
      feedMsgErr = true
      return
    commitSettings(feeds, daemonDraft)
  dialog = dlgNone
  focusField = -1
  dropOpen = false

proc closeDialog() =
  ## Cancel / Esc / click outside / the X of the about window: changes of the settings window are dropped.
  if dialog == dlgSettings: ai = aiSaved
  dialog = dlgNone
  focusField = -1
  dropOpen = false

proc startDaemonCheck() =
  if daemonTesting: return
  if daemonDraft.url.strip().len == 0:
    daemonOk = false
    daemonMsg = "Enter the address of the external FeedDaemon."
    return
  daemonTesting = true
  daemonOk = false
  daemonMsg = "Testing…"
  startDaemonTest(daemonDraft.url, daemonDraft.token.strip(), daemonDraft.insecure)

proc daemonTestFinished() =
  let reason = finishDaemonTest()
  daemonTesting = false
  daemonOk = reason.len == 0
  daemonMsg = if daemonOk: "Connection ok." else: "Connection failed: " & reason

proc daemonClick(i: int) =
  case i
  of 0:
    daemonDraft.useLocal = not daemonDraft.useLocal
    if daemonDraft.useLocal: daemonDraft.useRemote = false
  of 1:
    daemonDraft.useRemote = not daemonDraft.useRemote
    if daemonDraft.useRemote: daemonDraft.useLocal = false
  of 2: daemonDraft.insecure = not daemonDraft.insecure
  of 3: daemonFound = localDaemonFound()
  of 4: startDaemonCheck()
  else: daemonTokenShown = not daemonTokenShown

proc addFeed() =
  ## "Add": form and duplicate check first, then the network check on a helper thread.
  let url = newUrl.strip()
  if url.len == 0 or feedBusy: return
  let before = cleanFeeds(feedRows).len
  var candidate = feedRows
  candidate.add FeedCfg(url: url, enabled: true)
  if cleanFeeds(candidate).len <= before:
    feedMsg = "Not a valid http(s) address, or the feed is already in the list."
    feedMsgErr = true
    return
  feedBusy = true
  feedMsg = "Checking feed…"
  feedMsgErr = false
  startFeedCheck(url)

proc feedCheckFinished() =
  let r = finishFeedCheck()
  feedBusy = false
  if dialog != dlgSettings: return
  let problem = feedCheckMessage(r.status)
  if problem.len > 0:
    feedMsg = problem
    feedMsgErr = true
    return
  let before = cleanFeeds(feedRows).len
  var candidate = feedRows
  candidate.add FeedCfg(url: r.url, name: strutils.splitWhitespace(r.title).join(" "), enabled: true)
  let cleaned = cleanFeeds(candidate)
  if cleaned.len <= before:
    feedMsg = "Not a valid http(s) address, or the feed is already in the list."
    feedMsgErr = true
    return
  feedRows.insert(cleaned[^1], 0)             # on top: visible at once
  newUrl = ""
  feedScroll = 0
  feedMsg = "Feed found (" & cleaned[^1].name & "), applies with OK."
  feedMsgErr = false

proc drawMenuButton() =
  let r = menuRect()
  let hot = hotIn(r) or menuOpen
  if hot: fill(r, 6, theme.grid)
  for k in 0 .. 2:
    fillC(rect(r.left + 6, r.top + 8 + float32(k) * 5, menuBtn - 12, 2), if hot: theme.text else: theme.dim)
  addHit(r, rect(0, 0, winW, winH), hkMenu, 0)

proc drawMenuPopup() =
  let pr = menuPopupRect()
  fill(pr, 8, theme.tipBg)
  stroke(pr, 8, 1, theme.tipBorder)
  for i, name in menuItems:
    let r = rect(pr.left + 5, pr.top + 5 + float32(i) * 30, pr.right - pr.left - 10, 30)
    if hotIn(r, true): fill(r, 6, theme.grid)
    text(name, fTitle, rect(r.left + 12, r.top + 6, r.right - r.left - 24, 20), theme.text)
    hits.add Hit(r: r, kind: hkMenuItem, idx: i)

proc radioRow(y: float32, label: string, on: bool, kind: HitKind, idx: int, x0, w: float32) =
  let r = rect(x0 - 6, y, w + 12, 26)
  if hotIn(r, true): fill(r, 6, theme.grid)
  strokeCircle(x0 + 7, y + 13, 6, 1.5, if on: theme.accent else: theme.faint)
  if on: fillCircle(x0 + 7, y + 13, 3, if on: theme.accent else: theme.faint)
  text(label, fSmall, rect(x0 + 22, y + 5, w - 22, 16), if on: theme.text else: theme.dim)
  hits.add Hit(r: r, kind: kind, idx: idx)

proc drawDialogFrame(title: string, closeX = true): Box =
  ## Dimmed backdrop, the window with its title and close button; returns the window rectangle.
  fillC(rect(0, 0, winW, winH), rgb(0x000000, 0.45))
  let dr = dialogRect()
  fill(dr, 12, theme.tipBg)
  stroke(dr, 12, 1, theme.tipBorder)
  text(title, fTitle, rect(dr.left + 20, dr.top + 14, dr.right - dr.left - 70, 22), theme.text)
  if closeX:
    let cr = rect(dr.right - 40, dr.top + 8, 30, 30)
    if hotIn(cr, true): fill(cr, 6, theme.grid)
    let cx = cr.left + 15
    let cy = cr.top + 15
    line(cx - 5, cy - 5, cx + 5, cy + 5, 1.4, theme.dim)
    line(cx - 5, cy + 5, cx + 5, cy - 5, 1.4, theme.dim)
    hits.add Hit(r: cr, kind: hkClose)
  fillC(rect(dr.left, dr.top + 46, dr.right - dr.left, 1), theme.tipBorder)
  dr

proc drawTabs(dr: Box): float32 =
  ## Tab strip under the title; returns the y where the tab's content starts.
  var x = dr.left + 24
  let y = dr.top + 56
  for i, name in settingsTabs:
    let tw = 24 + float32(name.len) * 8
    let r = rect(x, y, tw, 28)
    let on = i == settingsTab
    if hotIn(r, true) and not on: fill(r, 6, theme.grid)
    text(name, fTitle, rect(x + 12, y + 5, tw - 24, 20), if on: theme.text else: theme.dim)
    if on: fillC(rect(x + 6, y + 27, tw - 12, 2), theme.accent)
    hits.add Hit(r: r, kind: hkTab, idx: i)
    x += tw + 4
  fillC(rect(dr.left + 20, y + 29, dr.right - dr.left - 40, 1), theme.tipBorder)
  y + 44

proc fieldBox(r: Box, focused: bool) =
  fill(r, 6, theme.bg)
  stroke(r, 6, 1, if focused: theme.accent else: theme.tipBorder)

proc drawTabKi(dr: Box, top: float32) =
  let x0 = dr.left + 24
  let w = dr.right - dr.left - 48
  var y = top
  text("AI provider", fQuad, rect(x0, y, w, 16), theme.dim)
  y += 22
  for i, p in aiProviders:
    radioRow(y, p.label, p.id == ai.provider, hkProvider, i, x0, w)
    y += 27
  y += 10
  let cur = curProvider()
  if cur.modelsUrl.len == 0:
    if cur.note.len > 0: text(cur.note, fAxisL, rect(x0, y, w, 32), theme.faint)
  else:
    var dropBox: Box
    if cur.keyEnv.len > 0:
      text("API token", fQuad, rect(x0, y, w, 16), theme.dim)
      y += 22
      let kr = rect(x0, y, w, 30)
      fieldBox(kr, focusField == fToken)
      hits.add Hit(r: kr, kind: hkField, idx: fToken)
      let key = curKey()
      let shown = if keyShown: key else: "•".repeat(key.len)
      let showR = rect(kr.right - 52, y + 4, 46, 22)
      let tw = w - 70
      if key.len == 0 and focusField != fToken:
        let env = getEnv(cur.keyEnv).len > 0
        text(if env: "using " & cur.keyEnv else: "paste your key here (Ctrl+V)", fSmall, rect(kr.left + 10, y + 7, tw, 16), theme.faint)
      else:
        # show the end of a long token, where the typing happens
        let vis = if shown.runeLen > 44: "…" & shown.runeSubStr(shown.runeLen - 43) else: shown
        text(vis & (if focusField == fToken: "|" else: ""), fSmall, rect(kr.left + 10, y + 7, tw, 16), theme.text)
      text(if keyShown: "hide" else: "show", fAxisR, rect(showR.left, y + 8, showR.right - showR.left, 16),
           if hotIn(showR, true): theme.accent else: theme.dim)
      hits.add Hit(r: showR, kind: hkReveal)
      y += 40
    text("Model", fQuad, rect(x0, y, w, 16), theme.dim)
    y += 22
    dropBox = rect(x0, y, w, 30)
    fieldBox(dropBox, dropOpen)
    let cm = curModel()
    text(if cm.len > 0: cm else: "", fSmall, rect(dropBox.left + 10, y + 7, w - 40, 16), theme.text)
    text("▾", fSmall, rect(dropBox.right - 28, y + 7, 20, 16), theme.dim)
    hits.add Hit(r: dropBox, kind: hkDropdown)
    y += 42
    let br0 = rect(x0, y, 150, 30)
    let enabled = not testing
    fill(br0, 6, if enabled and hotIn(br0, true): theme.accent else: theme.grid)
    text(if testing: "Testing…" else: "Test connection", fTitleC, rect(br0.left, y + 5, 150, 20),
         if enabled and hotIn(br0, true): theme.pillText else: theme.text)
    if enabled: hits.add Hit(r: br0, kind: hkTest)
    if testMsg.len > 0:
      text(testMsg, fAxisL, rect(x0 + 164, y + 7, w - 164, 16),
           if testing: theme.dim elif testOk: theme.optimist else: theme.sceptic)
    y += 40
    # the open list is drawn last so it covers what lies below the field
    if dropOpen:
      let ms = modelChoices()
      let shownRows = max(1, min(dropRows, ms.len))
      dropScroll = clamp(dropScroll, 0, max(0, ms.len - shownRows))
      let lr = rect(dropBox.left, dropBox.bottom + 2, w, float32(shownRows) * 26 + 8)
      fill(lr, 6, theme.tipBg)
      stroke(lr, 6, 1, theme.tipBorder)
      if ms.len == 0:
        text("No models yet: press Test connection", fAxisL, rect(lr.left + 10, lr.top + 8, w - 20, 16), theme.faint)
      for k in 0 ..< shownRows:
        let mi = dropScroll + k
        if mi >= ms.len: break
        let rr = rect(lr.left + 4, lr.top + 4 + float32(k) * 26, w - 8 - 8, 26)
        if hotIn(rr, true): fill(rr, 4, theme.grid)
        text(ms[mi], fSmall, rect(rr.left + 8, rr.top + 5, rr.right - rr.left - 12, 16),
             if ms[mi] == cm: theme.accent else: theme.text)
        hits.add Hit(r: rr, kind: hkModel, idx: mi)
      if ms.len > shownRows:                 # scroll bar
        let th = (lr.bottom - lr.top - 8) * float32(shownRows) / float32(ms.len)
        let ty = lr.top + 4 + (lr.bottom - lr.top - 8 - th) * float32(dropScroll) / float32(ms.len - shownRows)
        fillC(rect(lr.right - 7, ty, 3, th), theme.gridStrong)

proc fieldLabel(v: string, r: Box, focused: bool): string =
  ## What fits into a field: the end of the text while typing, otherwise its beginning.
  let maxChars = max(4, int((r.right - r.left - 18) / 6.3))
  result = v
  if v.runeLen > maxChars:
    result = if focused: "…" & v.runeSubStr(v.runeLen - maxChars + 1) else: v.runeSubStr(0, maxChars - 1) & "…"
  if focused: result.add "|"

proc drawTabFeeds(dr: Box, top: float32) =
  const rowH = 34'f32
  let x0 = dr.left + 24
  let w = dr.right - dr.left - 48
  let addTop = dr.bottom - 120
  let lr = rect(x0, top, w, addTop - 10 - top)
  fill(lr, 8, theme.bg)
  stroke(lr, 8, 1, theme.tipBorder)
  let listH = lr.bottom - lr.top
  let contentH = float32(max(1, feedRows.len)) * rowH + 8
  feedMax = max(0'f32, contentH - listH)
  feedScroll = clamp(feedScroll, 0'f32, feedMax)
  let clip = rect(lr.left + 1, lr.top + 1, w - 2, listH - 2)
  pushClip(clip)
  if feedRows.len == 0:
    text("No feeds: at least one is needed.", fSmall, rect(lr.left + 14, lr.top + 12, w - 28, 16), theme.faint)
  let nameW = 160'f32
  let urlX = x0 + 40 + nameW + 8
  let urlW = x0 + w - 16 - 28 - 8 - urlX
  for i in 0 ..< feedRows.len:
    let y = lr.top + 4 + float32(i) * rowH - feedScroll
    if y + 30 < lr.top or y > lr.bottom: continue
    # enabled checkbox
    let cb = rect(x0 + 12, y + 5, 18, 18)
    stroke(cb, 4, 1.5, if feedRows[i].enabled: theme.accent else: theme.faint)
    if feedRows[i].enabled:
      line(cb.left + 4, cb.top + 9, cb.left + 8, cb.top + 13, 1.8, if feedRows[i].enabled: theme.accent else: theme.faint)
      line(cb.left + 8, cb.top + 13, cb.left + 14, cb.top + 5, 1.8, if feedRows[i].enabled: theme.accent else: theme.faint)
    addHit(rect(x0 + 6, y, 30, 28), clip, hkFeedOn, i)
    # name and address
    for (id, fr) in [(fNameBase + i, rect(x0 + 40, y, nameW, 28)), (fUrlBase + i, rect(urlX, y, urlW, 28))]:
      fieldBox(fr, focusField == id)
      text(fieldLabel(getField(id), fr, focusField == id), fSmall, rect(fr.left + 8, fr.top + 6, fr.right - fr.left - 12, 16),
           if id >= fUrlBase: theme.dim else: theme.text)
      addHit(fr, clip, hkField, id)
    # delete
    let dl = rect(urlX + urlW + 8, y, 28, 28)
    let hotDel = hotIn(dl, true)
    if hotDel: fill(dl, 6, theme.grid)
    line(dl.left + 9, dl.top + 9, dl.left + 19, dl.top + 19, 1.4, if hotDel: theme.sceptic else: theme.dim)
    line(dl.left + 9, dl.top + 19, dl.left + 19, dl.top + 9, 1.4, if hotDel: theme.sceptic else: theme.dim)
    addHit(dl, clip, hkFeedDel, i)
  popClip()
  if feedMax > 0:
    let th = max(20'f32, (listH - 8) * listH / contentH)
    let ty = lr.top + 4 + (listH - 8 - th) * feedScroll / feedMax
    fillC(rect(lr.right - 7, ty, 3, th), theme.gridStrong)
  # add
  let ur = rect(x0, addTop, w - 130, 30)
  fieldBox(ur, focusField == fNewUrl)
  if newUrl.len == 0 and focusField != fNewUrl:
    text("https://…  address of an RSS/Atom feed", fSmall, rect(ur.left + 10, addTop + 7, ur.right - ur.left - 20, 16), theme.faint)
  else:
    text(fieldLabel(newUrl, ur, focusField == fNewUrl), fSmall, rect(ur.left + 10, addTop + 7, ur.right - ur.left - 20, 16), theme.text)
  hits.add Hit(r: ur, kind: hkField, idx: fNewUrl)
  let ab = rect(x0 + w - 120, addTop, 120, 30)
  let hotAdd = hotIn(ab, true) and not feedBusy
  fill(ab, 6, if hotAdd: theme.accent else: theme.grid)
  text(if feedBusy: "Checking…" else: "Add", fTitleC, rect(ab.left, addTop + 5, 120, 20), if hotAdd: theme.pillText else: theme.text)
  if not feedBusy: hits.add Hit(r: ab, kind: hkFeedAdd)
  text("Checked when added. Enter adds too. Changes apply with OK.", fAxisL, rect(x0, addTop + 38, w, 16), theme.faint)

proc checkBox(x, y: float32, label: string, on: bool, idx: int, w: float32) =
  let cb = rect(x, y + 3, 18, 18)
  let hot = hotIn(rect(x - 4, y, w, 26), true)
  stroke(cb, 4, 1.5, if on: theme.accent elif hot: theme.dim else: theme.faint)
  if on:
    line(cb.left + 4, cb.top + 9, cb.left + 8, cb.top + 13, 1.8, if on: theme.accent elif hot: theme.dim else: theme.faint)
    line(cb.left + 8, cb.top + 13, cb.left + 14, cb.top + 5, 1.8, if on: theme.accent elif hot: theme.dim else: theme.faint)
  text(label, fSmall, rect(x + 28, y + 5, w - 32, 16), theme.text)
  hits.add Hit(r: rect(x - 4, y, w, 26), kind: hkDaemon, idx: idx)

proc smallButton(r: Box, label: string, idx: int, enabled = true) =
  let hot = hotIn(r, true) and enabled
  fill(r, 6, if hot: theme.accent else: theme.grid)
  text(label, fTitleC, rect(r.left, r.top + 5, r.right - r.left, 20), if hot: theme.pillText else: theme.text)
  if enabled: hits.add Hit(r: r, kind: hkDaemon, idx: idx)

proc drawTabDaemon(dr: Box, top: float32) =
  let x0 = dr.left + 24
  let w = dr.right - dr.left - 48
  var y = top
  text(if daemonFound: "A local FeedDaemon was found." else: "No local FeedDaemon found.", fSmall,
       rect(x0, y + 6, w - 170, 16), theme.text)
  smallButton(rect(x0 + w - 150, y, 150, 30), "Search again", 3)
  y += 40
  if daemonFound:
    checkBox(x0, y, "Use the local FeedDaemon", daemonDraft.useLocal, 0, w)
    text("It fetches the feeds for all programs; EchoChamber only reads the result.", fAxisL,
         rect(x0 + 28, y + 26, w - 28, 16), theme.faint)
    y += 58
  checkBox(x0, y, "Connect to an external FeedDaemon", daemonDraft.useRemote, 1, w)
  y += 36
  let lw = 70'f32
  text("Address", fSmall, rect(x0, y + 7, lw, 16), theme.dim)
  let ur = rect(x0 + lw, y, w - lw, 30)
  fieldBox(ur, focusField == fDaemonUrl)
  text(fieldLabel(daemonDraft.url, ur, focusField == fDaemonUrl), fSmall,
       rect(ur.left + 10, y + 7, ur.right - ur.left - 20, 16), theme.text)
  hits.add Hit(r: ur, kind: hkField, idx: fDaemonUrl)
  y += 34
  text("e.g. http://server:8765, over the internet use https or a VPN/SSH tunnel.", fAxisL,
       rect(x0 + lw, y, w - lw, 16), theme.faint)
  y += 26
  text("Token", fSmall, rect(x0, y + 7, lw, 16), theme.dim)
  let tr0 = rect(x0 + lw, y, w - lw - 56, 30)
  fieldBox(tr0, focusField == fDaemonToken)
  let tok = if daemonTokenShown: daemonDraft.token else: "•".repeat(daemonDraft.token.len)
  text(fieldLabel(tok, tr0, focusField == fDaemonToken), fSmall,
       rect(tr0.left + 10, y + 7, tr0.right - tr0.left - 20, 16), theme.text)
  hits.add Hit(r: tr0, kind: hkField, idx: fDaemonToken)
  let eye = rect(x0 + w - 50, y, 50, 30)
  text(if daemonTokenShown: "hide" else: "show", fAxisR, rect(eye.left, y + 8, 50, 16),
       if hotIn(eye, true): theme.accent else: theme.dim)
  hits.add Hit(r: eye, kind: hkDaemon, idx: 5)
  y += 34
  text("Created on the server with: feeddaemon token create echochamber", fAxisL,
       rect(x0 + lw, y, w - lw, 16), theme.faint)
  y += 26
  checkBox(x0 + lw, y, "Ignore certificate errors (self-signed https)", daemonDraft.insecure, 2, w - lw)
  y += 40
  smallButton(rect(x0, y, 150, 30), if daemonTesting: "Testing…" else: "Test connection", 4, not daemonTesting)
  if daemonMsg.len > 0:
    text(daemonMsg, fAxisL, rect(x0 + 164, y + 7, w - 164, 16),
         if daemonTesting: theme.dim elif daemonOk: theme.optimist else: theme.sceptic)

proc drawSettings() =
  let dr = drawDialogFrame("Settings", closeX = false)
  let top = drawTabs(dr)
  case settingsTab
  of 0: drawTabFeeds(dr, top)
  of 2: drawTabDaemon(dr, top)
  else: drawTabKi(dr, top)
  # footer: a note or message on the left, Cancel / OK on the right
  let x0 = dr.left + 24
  let w = dr.right - dr.left - 48
  if settingsTab == 0 and feedMsg.len > 0:
    text(feedMsg, fAxisL, rect(x0, dr.bottom - 38, w - 190, 16),
         if feedMsgErr: theme.sceptic elif feedBusy: theme.dim else: theme.optimist)
  elif settingsTab == 1:
    text("The token is stored in plain text.", fAxisL, rect(x0, dr.bottom - 38, w - 190, 16), theme.faint)
  for (k, label, bx) in [(hkCancel, "Cancel", dr.right - 24 - 172), (hkOk, "OK", dr.right - 24 - 80)]:
    let r = rect(bx, dr.bottom - 52, 80, 32)
    let hot = hotIn(r, true)
    let primary = k == hkOk
    fill(r, 6, if primary: (if hot: theme.text else: theme.accent) elif hot: theme.gridStrong else: theme.grid)
    text(label, fTitleC, rect(r.left, r.top + 6, 80, 20), if primary: theme.pillText else: theme.text)
    hits.add Hit(r: r, kind: k)

proc drawAbout() =
  let dr = drawDialogFrame("About EchoChamber")
  let x0 = dr.left + 24
  let w = dr.right - dr.left - 48
  drawBgra(aboutIconData, aboutIconSize, rect(x0, dr.top + 62, 128, 128))
  let tx = x0 + 144
  text("Shows how differently publishers cover the same story.", fSmall, rect(tx, dr.top + 62, w - 144, 52), theme.text)
  text("Tone and fact density are scored offline from title and teaser, stories are grouped by shared keywords.",
       fSmall, rect(tx, dr.top + 118, w - 144, 72), theme.dim)
  text("Data folder", fQuad, rect(x0, dr.top + 206, w, 16), theme.dim)
  text(dataFolder(), fAxisL, rect(x0, dr.top + 226, w, 32), theme.faint)

proc stampStr(ts: int64): string =
  fromUnix(ts).local.format("yyyy-MM-dd HH:mm:ss") & "  (" & ago(ts) & ")"

proc drawDebug() =
  let dr = drawDialogFrame("Debug: timestamps")
  let x0 = dr.left + 24
  let w = dr.right - dr.left - 48
  let nowT = getTime()
  var y = dr.top + 60
  text("Now (local)   " & nowT.local.format("yyyy-MM-dd HH:mm:ss zzz"), fSmall, rect(x0, y, w, 16), theme.text)
  y += 20
  text("Now (UTC)     " & nowT.utc.format("yyyy-MM-dd HH:mm:ss") & "    unix " & $nowT.toUnix, fSmall, rect(x0, y, w, 16), theme.text)
  y += 28
  type Span = object
    n: int
    oldest, newest: int64
  var perDomain: Table[string, Span]
  var all = Span(oldest: high(int64), newest: low(int64))
  var stampedNow = 0
  let nowU = nowT.toUnix
  for p in pts:
    let t = p.publishedAt
    if t >= nowU - 2: inc stampedNow            # the worker uses the fetch time when a feed has no usable date
    inc all.n
    all.oldest = min(all.oldest, t)
    all.newest = max(all.newest, t)
    var s = perDomain.getOrDefault(p.domain, Span(oldest: high(int64), newest: low(int64)))
    inc s.n
    s.oldest = min(s.oldest, t)
    s.newest = max(s.newest, t)
    perDomain[p.domain] = s
  if all.n == 0:
    text("No articles loaded.", fSmall, rect(x0, y, w, 16), theme.faint)
    return
  text("Articles      " & $all.n & "    stamped ≈ now: " & $stampedNow, fSmall, rect(x0, y, w, 16), theme.text)
  y += 20
  text("Newest        " & stampStr(all.newest), fSmall, rect(x0, y, w, 16), theme.text)
  y += 20
  text("Oldest        " & stampStr(all.oldest), fSmall, rect(x0, y, w, 16), theme.text)
  y += 30
  text("By publisher", fQuad, rect(x0, y, w, 16), theme.dim)
  y += 22
  var doms: seq[(string, Span)]
  for d, s in perDomain: doms.add (d, s)
  doms.sort(proc (a, b: (string, Span)): int = cmp(b[1].newest, a[1].newest))
  const rowH = 44'f32
  let lr = rect(x0, y, w, dr.bottom - 20 - y)
  fill(lr, 8, theme.bg)
  stroke(lr, 8, 1, theme.tipBorder)
  let listH = lr.bottom - lr.top
  let contentH = float32(doms.len) * rowH + 8
  debugMax = max(0'f32, contentH - listH)
  debugScroll = clamp(debugScroll, 0'f32, debugMax)
  pushClip(rect(lr.left + 1, lr.top + 1, w - 2, listH - 2))
  for i, (d, s) in doms:
    let ry = lr.top + 4 + float32(i) * rowH - debugScroll
    if ry + rowH < lr.top or ry > lr.bottom: continue
    text(d & "  ·  " & $s.n & " articles", fSmall, rect(lr.left + 12, ry + 2, w - 24, 16), theme.text)
    text("newest " & stampStr(s.newest) & "   oldest " & stampStr(s.oldest), fAxisL, rect(lr.left + 12, ry + 21, w - 24, 16), theme.faint)
  popClip()
  if debugMax > 0:
    let th = max(20'f32, (listH - 8) * listH / contentH)
    let ty = lr.top + 4 + (listH - 8 - th) * debugScroll / debugMax
    fillC(rect(lr.right - 7, ty, 3, th), theme.gridStrong)

# ---- the platform's own settings window (nativeSettings) -----------------------------------------------------
type NativeSettings* = object
  ## What the platform's settings window edits and hands back with OK.
  ai*: AiSettings
  feeds*: seq[FeedCfg]
  useLocal*, useRemote*, insecure*, localFound*: bool
  url*, token*: string

proc nativeSettingsLoad*(): NativeSettings =
  openSettingsDraft()
  NativeSettings(ai: ai, feeds: feedRows, useLocal: daemonDraft.useLocal, useRemote: daemonDraft.useRemote,
                 insecure: daemonDraft.insecure, localFound: daemonFound, url: daemonDraft.url, token: daemonDraft.token)

proc nativeModels*(provider: string): seq[string] = modelLists.getOrDefault(provider)

proc nativeSettingsApply*(n: NativeSettings) =
  ## OK of the platform's window. The caller has checked that `n.feeds` holds at least one valid feed.
  ai = n.ai
  commitSettings(cleanFeeds(n.feeds), DaemonDraft(useLocal: n.useLocal, useRemote: n.useRemote, insecure: n.insecure,
                                                   url: n.url, token: n.token))
  requestRedraw()

proc nativeSettingsCancelled*() =
  ai = aiSaved
