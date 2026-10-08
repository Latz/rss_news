## Hamburger button (top left) with its dropdown (Settings, About, Quit) and the two modal windows
## (settings: AI provider and model; about). `include`d into echochamber.nim after panels.nim.
## Choices in the settings window are written to settings.json ("ai") at once.

const menuBtn = 28'f32

proc curProviderOf(id: string): AiProvider = aiProviders[providerIndex(id)]

const settingsTabs = ["KI"]      ## one entry per tab of the settings window; add the name here and a branch in drawSettings

var
  ai: AiSettings
  aiSaved: AiSettings                      ## state when the settings window was opened (Cancel returns to it)
  settingsTab = 0

var usageLog: seq[UsageEntry]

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
  text(line, fAxisR, rect(winW - marginX - 520, 38, 520, 16), theme.dim)
  if titleMsg.len > 0:
    text(titleMsg, fAxisR, rect(winW - marginX - 520, 54, 520, 16), if titleFailed: theme.sceptic else: theme.faint)

proc menuRect(): D2DRect = rect(10, 10, menuBtn, menuBtn)

const dropRows = 7                ## visible rows of the model dropdown

var
  modelLists: Table[string, seq[string]]   ## provider id -> models fetched by "Test connection" (not persisted)
  keyFocus = false                         ## the token field takes typed characters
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

proc chooseProvider(i: int) =
  if i < 0 or i >= aiProviders.len or aiProviders[i].id == ai.provider: return
  ai.provider = aiProviders[i].id
  dropOpen = false
  keyFocus = false
  testMsg = ""

proc chooseModel(i: int) =
  let ms = modelChoices()
  if i < 0 or i >= ms.len: return
  ai.picks[ai.provider] = ms[i]
  dropOpen = false

proc typeKey(s: string) =
  ## Appends to the token (no whitespace or control characters: it ends up in an HTTP header).
  var add = ""
  for c in s:
    if c > ' ' and c < '': add.add c
  if add.len == 0: return
  ai.keys[ai.provider] = curKey() & add

proc backspaceKey() =
  let k = curKey()
  if k.len == 0: return
  if k.len == 1: ai.keys.del ai.provider
  else: ai.keys[ai.provider] = k[0 ..< k.len - 1]

proc pasteKey() =
  if OpenClipboard(hwnd) == 0: return
  defer: CloseClipboard()
  let h = GetClipboardData(CF_UNICODETEXT)
  if h == 0: return
  let p = cast[PWCHAR](GlobalLock(h))
  if p == nil: return
  let t = $p
  GlobalUnlock(h)
  typeKey(t)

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
  startModelTest(hwnd, ai.provider, token)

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
  startTitles(hwnd, ai.provider, model, token, jobs)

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

proc pickMenuItem(i: int) =
  menuOpen = false
  case i
  of 0:
    dialog = dlgSettings
    aiSaved = ai
    keyFocus = false
    dropOpen = false
  of 1: dialog = dlgAbout
  else: PostMessageW(hwnd, WM_CLOSE, 0, 0)

proc applySettings() =
  ## OK: keep and store what was changed in the settings window.
  if dialog == dlgSettings:
    saveAi(ai)
    titleFailed = false
    titleMsg = ""
    maybeStartTitles()
  dialog = dlgNone
  keyFocus = false
  dropOpen = false

proc closeDialog() =
  ## Cancel / Esc / click outside / the X of the about window: changes of the settings window are dropped.
  if dialog == dlgSettings: ai = aiSaved
  dialog = dlgNone
  keyFocus = false
  dropOpen = false

proc drawMenuButton() =
  let r = menuRect()
  let hot = hotIn(r) or menuOpen
  if hot: fillRound(rt, r, 6, (setColor(br, theme.grid); br))
  for k in 0 .. 2:
    fillC(rect(r.left + 6, r.top + 8 + float32(k) * 5, menuBtn - 12, 2), if hot: theme.text else: theme.dim)
  addHit(r, rect(0, 0, winW, winH), hkMenu, 0)

proc drawMenuPopup() =
  let pr = menuPopupRect()
  fillRound(rt, pr, 8, (setColor(br, theme.tipBg); br))
  setColor(br, theme.tipBorder)
  strokeRound(rt, pr, 8, 1, br)
  for i, name in menuItems:
    let r = rect(pr.left + 5, pr.top + 5 + float32(i) * 30, pr.right - pr.left - 10, 30)
    if hotIn(r, true): fillRound(rt, r, 6, (setColor(br, theme.grid); br))
    text(name, fTitle, rect(r.left + 12, r.top + 6, r.right - r.left - 24, 20), theme.text)
    hits.add Hit(r: r, kind: hkMenuItem, idx: i)

proc radioRow(y: float32, label: string, on: bool, kind: HitKind, idx: int, x0, w: float32) =
  let r = rect(x0 - 6, y, w + 12, 26)
  if hotIn(r, true): fillRound(rt, r, 6, (setColor(br, theme.grid); br))
  setColor(br, if on: theme.accent else: theme.faint)
  strokeEllipse(rt, x0 + 7, y + 13, 6, 1.5, br)
  if on: fillEllipse(rt, x0 + 7, y + 13, 3, br)
  text(label, fSmall, rect(x0 + 22, y + 5, w - 22, 16), if on: theme.text else: theme.dim)
  hits.add Hit(r: r, kind: kind, idx: idx)

proc drawDialogFrame(title: string, closeX = true): D2DRect =
  ## Dimmed backdrop, the window with its title and close button; returns the window rectangle.
  fillC(rect(0, 0, winW, winH), rgb(0x000000, 0.45))
  let dr = dialogRect()
  fillRound(rt, dr, 12, (setColor(br, theme.tipBg); br))
  setColor(br, theme.tipBorder)
  strokeRound(rt, dr, 12, 1, br)
  text(title, fTitle, rect(dr.left + 20, dr.top + 14, dr.right - dr.left - 70, 22), theme.text)
  if closeX:
    let cr = rect(dr.right - 40, dr.top + 8, 30, 30)
    if hotIn(cr, true): fillRound(rt, cr, 6, (setColor(br, theme.grid); br))
    let cx = cr.left + 15
    let cy = cr.top + 15
    setColor(br, theme.dim)
    drawLine(rt, cx - 5, cy - 5, cx + 5, cy + 5, 1.4, br)
    drawLine(rt, cx - 5, cy + 5, cx + 5, cy - 5, 1.4, br)
    hits.add Hit(r: cr, kind: hkClose)
  fillC(rect(dr.left, dr.top + 46, dr.right - dr.left, 1), theme.tipBorder)
  dr

proc drawTabs(dr: D2DRect): float32 =
  ## Tab strip under the title; returns the y where the tab's content starts.
  var x = dr.left + 24
  let y = dr.top + 56
  for i, name in settingsTabs:
    let tw = 24 + float32(name.len) * 8
    let r = rect(x, y, tw, 28)
    let on = i == settingsTab
    if hotIn(r, true) and not on: fillRound(rt, r, 6, (setColor(br, theme.grid); br))
    text(name, fTitle, rect(x + 12, y + 5, tw - 24, 20), if on: theme.text else: theme.dim)
    if on: fillC(rect(x + 6, y + 27, tw - 12, 2), theme.accent)
    hits.add Hit(r: r, kind: hkTab, idx: i)
    x += tw + 4
  fillC(rect(dr.left + 20, y + 29, dr.right - dr.left - 40, 1), theme.tipBorder)
  y + 44

proc fieldBox(r: D2DRect, focused: bool) =
  fillRound(rt, r, 6, (setColor(br, theme.bg); br))
  setColor(br, if focused: theme.accent else: theme.tipBorder)
  strokeRound(rt, r, 6, 1, br)

proc drawTabKi(dr: D2DRect, top: float32) =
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
    var dropBox: D2DRect
    if cur.keyEnv.len > 0:
      text("API token", fQuad, rect(x0, y, w, 16), theme.dim)
      y += 22
      let kr = rect(x0, y, w, 30)
      fieldBox(kr, keyFocus)
      hits.add Hit(r: kr, kind: hkKeyField)
      let key = curKey()
      let shown = if keyShown: key else: "•".repeat(key.len)
      let showR = rect(kr.right - 52, y + 4, 46, 22)
      let tw = w - 70
      if key.len == 0 and not keyFocus:
        let env = getEnv(cur.keyEnv).len > 0
        text(if env: "using " & cur.keyEnv else: "paste your key here (Ctrl+V)", fSmall, rect(kr.left + 10, y + 7, tw, 16), theme.faint)
      else:
        # show the end of a long token, where the typing happens
        let vis = if shown.runeLen > 44: "…" & shown.runeSubStr(shown.runeLen - 43) else: shown
        text(vis & (if keyFocus: "|" else: ""), fSmall, rect(kr.left + 10, y + 7, tw, 16), theme.text)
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
    fillRound(rt, br0, 6, (setColor(br, if enabled and hotIn(br0, true): theme.accent else: theme.grid); br))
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
      fillRound(rt, lr, 6, (setColor(br, theme.tipBg); br))
      setColor(br, theme.tipBorder)
      strokeRound(rt, lr, 6, 1, br)
      if ms.len == 0:
        text("No models yet: press Test connection", fAxisL, rect(lr.left + 10, lr.top + 8, w - 20, 16), theme.faint)
      for k in 0 ..< shownRows:
        let mi = dropScroll + k
        if mi >= ms.len: break
        let rr = rect(lr.left + 4, lr.top + 4 + float32(k) * 26, w - 8 - 8, 26)
        if hotIn(rr, true): fillRound(rt, rr, 4, (setColor(br, theme.grid); br))
        text(ms[mi], fSmall, rect(rr.left + 8, rr.top + 5, rr.right - rr.left - 12, 16),
             if ms[mi] == cm: theme.accent else: theme.text)
        hits.add Hit(r: rr, kind: hkModel, idx: mi)
      if ms.len > shownRows:                 # scroll bar
        let th = (lr.bottom - lr.top - 8) * float32(shownRows) / float32(ms.len)
        let ty = lr.top + 4 + (lr.bottom - lr.top - 8 - th) * float32(dropScroll) / float32(ms.len - shownRows)
        fillC(rect(lr.right - 7, ty, 3, th), theme.gridStrong)
  text("The token is stored in plain text.", fAxisL, rect(x0, dr.bottom - 38, w - 190, 16), theme.faint)
  for (k, label, bx) in [(hkCancel, "Cancel", dr.right - 24 - 172), (hkOk, "OK", dr.right - 24 - 80)]:
    let r = rect(bx, dr.bottom - 52, 80, 32)
    let hot = hotIn(r, true)
    let primary = k == hkOk
    fillRound(rt, r, 6, (setColor(br, if primary: (if hot: theme.text else: theme.accent) elif hot: theme.gridStrong else: theme.grid); br))
    text(label, fTitleC, rect(r.left, r.top + 6, 80, 20), if primary: theme.pillText else: theme.text)
    hits.add Hit(r: r, kind: k)

proc drawSettings() =
  let dr = drawDialogFrame("Settings", closeX = false)
  let top = drawTabs(dr)
  case settingsTab
  else: drawTabKi(dr, top)

proc drawAbout() =
  let dr = drawDialogFrame("About EchoChamber")
  let x0 = dr.left + 24
  let w = dr.right - dr.left - 48
  text("Shows how differently publishers cover the same story.", fSmall, rect(x0, dr.top + 62, w, 18), theme.text)
  text("Tone and fact density are scored offline from title and teaser, stories are grouped by shared keywords.",
       fSmall, rect(x0, dr.top + 88, w, 40), theme.dim)
  text("Data folder", fQuad, rect(x0, dr.top + 142, w, 16), theme.dim)
  text(dataFile("x").parentDir, fAxisL, rect(x0, dr.top + 162, w, 32), theme.faint)
