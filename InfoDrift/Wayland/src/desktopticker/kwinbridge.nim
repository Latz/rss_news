## Compositor bridge for reading/setting our own window position.
##
## On native Wayland a client is never told where its own window is, and
## cannot place itself: `QWidget.pos()` stays frozen at whatever was last
## set programmatically (verified with a per-frame polling trace), and
## `move()` has no effect once the window is mapped. Qt's saveGeometry(),
## KWindowConfig and hand-written kwinrulesrc entries all fail for the
## same underlying reason -- only the compositor knows and controls where
## a window is.
##
## KWin does expose a scripting engine over D-Bus, and code running inside
## it has that privileged access. So we generate a tiny KWin script and
## inject it at runtime to read or set our own geometry. Nothing has to be
## installed by the user: the script file is written by the app itself and
## unloaded again immediately after it runs.
##
## Reading a value back out is the awkward direction -- an injected script
## has no file I/O and we have no D-Bus service for it to call -- so it
## `print()`s a nonce-tagged line, which KWin forwards to the systemd
## journal, and we grep for that nonce. The nonce makes a stale line from
## an earlier run impossible to mistake for the current one.
##
## Everything here degrades to a no-op when KWin/qdbus/journalctl are
## missing, so the app still runs normally on non-KDE or X11 setups.

import std/[os, osproc, strutils, options, random]

const
  WindowClass = "desktopticker" # KWin resourceClass of our ticker window
  GeomMarker = "DTGEOM"
  # Widened after finding (via scripts/e2e-test.sh) that frameGeometry can
  # keep reporting a window's pre-drag position for a while after an
  # interactive startSystemMove() ends -- an early read doesn't fail, it
  # just silently returns the wrong (stale) value, so the retry budget
  # needs real margin, not just enough to cover journald's own latency.
  ReadRetries = 14
  ReadRetryDelayMs = 150

type
  WindowGeometry* = object
    x*, y*, width*, height*: int

proc qdbusExe(): string =
  ## Plasma 6 ships qdbus6; other setups may only have plain qdbus.
  for exe in ["qdbus6", "qdbus"]:
    let path = findExe(exe)
    if path.len > 0:
      return path
  ""

proc runCmd(exe: string, args: openArray[string]): string =
  if exe.len == 0:
    return ""
  try:
    # nimqc:ignore(sink/exec-process) reason="no shell: the given options leave out poEvalCommand"
    execProcess(exe, args = @args, options = {poUsePath, poStdErrToStdOut})
  except CatchableError:
    ""

proc kwinAvailable*(): bool =
  ## True when we can actually talk to a running KWin scripting service.
  let exe = qdbusExe()
  if exe.len == 0:
    return false
  runCmd(exe, ["org.kde.KWin", "/Scripting"]).contains("loadScript")

proc scriptPath(name: string): string =
  getConfigDir() / "desktopticker" / (name & ".js")

proc unloadKWinScript*(plugin: string) =
  let exe = qdbusExe()
  if exe.len > 0:
    discard runCmd(exe, ["org.kde.KWin", "/Scripting",
                         "org.kde.kwin.Scripting.unloadScript", plugin])

proc loadKWinScript(script, fileName, plugin: string): bool =
  ## Writes `js` to disk and starts it inside KWin. The script stays
  ## loaded (so any signal handlers it installed keep working) until
  ## `unloadKWinScript` is called.
  let exe = qdbusExe()
  if exe.len == 0:
    return false
  let path = scriptPath(fileName)
  try:
    createDir(path.parentDir)
    writeFile(path, script)
  except CatchableError:
    return false
  discard runCmd(exe, ["org.kde.KWin", "/Scripting",
                       "org.kde.kwin.Scripting.loadScript", path, plugin])
  discard runCmd(exe, ["org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting.start"])
  true

proc runKWinScript(script: string): bool =
  ## Runs `js` once and unloads it again. A fresh plugin name per call
  ## avoids any chance of KWin reusing a previously registered script.
  let plugin = "desktopticker-helper-" & $rand(1_000_000)
  result = loadKWinScript(script, "kwin-helper", plugin)
  if result:
    unloadKWinScript(plugin)

proc matchOurWindowJs(body: string): string =
  ## Wraps `body` in a loop over KWin's window list, narrowed to our own
  ## window. `w` is the matched window inside `body`.
  "for (const w of workspace.windowList()) {\n" &
  "  if (w.resourceClass == \"" & WindowClass & "\") {\n" &
  body &
  "  }\n" &
  "}\n"

proc setWindowGeometry*(x, y: int): bool {.discardable.} =
  ## Moves our window to absolute desktop coordinates (x, y). Size is left
  ## alone -- Qt's own resize path works fine, it's only position that the
  ## client can't control.
  runKWinScript(matchOurWindowJs(
    "    const g = w.frameGeometry;\n" &
    "    w.frameGeometry = { x: " & $x & ", y: " & $y &
      ", width: g.width, height: g.height };\n"))

proc setKeepAbove*(keepAbove: bool): bool {.discardable.} =
  ## Keeps our window above others. Same story as position: Qt's own
  ## WindowStaysOnTopHint flag has no effect on this Wayland/KWin setup --
  ## confirmed empirically (queried a running window's real w.keepAbove via
  ## KWin scripting: stayed false regardless of the Qt flag) -- so ask KWin
  ## directly instead, via the same bridge. Unlike position, this needs no
  ## remap/placement-watcher dance: keepAbove is a live-settable property
  ## on the existing mapped window, not something only decided at mapping
  ## time.
  runKWinScript(matchOurWindowJs(
    "    w.keepAbove = " & (if keepAbove: "true" else: "false") & ";\n"))

proc setSkipTaskbar*(skipTaskbar: bool): bool {.discardable.} =
  ## Hides our window from the taskbar. Same story as keepAbove: Qt::Tool
  ## (set on the widget at creation) is supposed to imply this on its own,
  ## but confirmed empirically it doesn't on this Wayland/KWin setup
  ## (queried a running window's real w.skipTaskbar: read false despite
  ## the Qt::Tool flag). No remap needed, same as keepAbove.
  runKWinScript(matchOurWindowJs(
    "    w.skipTaskbar = " & (if skipTaskbar: "true" else: "false") & ";\n"))

const PlacementWatcher* = "desktopticker-placement"

proc installPlacementWatcher*(x, y: int): bool {.discardable.} =
  ## Hooks KWin's windowAdded signal so our window is positioned the
  ## instant KWin maps it. Must be installed *before* the window is
  ## shown: placing it afterwards from a timer means it is briefly
  ## visible wherever KWin's own placement policy first put it.
  ##
  ## Caller must unload it again (see PlacementWatcher) once the window
  ## is up, otherwise it would keep yanking the window back after drags.
  unloadKWinScript(PlacementWatcher) # a stale one may survive a crash
  loadKWinScript(
    "function place(w) {\n" &
    "  if (w && w.resourceClass == \"" & WindowClass & "\") {\n" &
    "    const g = w.frameGeometry;\n" &
    "    w.frameGeometry = { x: " & $x & ", y: " & $y &
      ", width: g.width, height: g.height };\n" &
    "  }\n" &
    "}\n" &
    "workspace.windowAdded.connect(place);\n" &
    "for (const w of workspace.windowList()) place(w);\n",
    "kwin-placement", PlacementWatcher)

proc parseGeomLine(line, nonce: string): Option[WindowGeometry] =
  ## Expects "<marker>:<nonce>:<x>:<y>:<w>:<h>" somewhere in the line.
  let key = GeomMarker & ":" & nonce & ":"
  let idx = line.find(key)
  if idx < 0:
    return none(WindowGeometry)
  let parts = line[idx + key.len .. ^1].strip().split(":")
  if parts.len < 4:
    return none(WindowGeometry)
  try:
    some(WindowGeometry(x: parseInt(parts[0]), y: parseInt(parts[1]),
                        width: parseInt(parts[2]), height: parseInt(parts[3])))
  except ValueError:
    none(WindowGeometry)

proc readWindowGeometry*(): Option[WindowGeometry] =
  ## Asks KWin where our window actually is. Returns none if KWin, qdbus
  ## or journalctl are unavailable, or the window wasn't found.
  let journal = findExe("journalctl")
  if journal.len == 0:
    return none(WindowGeometry)
  let nonce = $rand(100_000_000)
  if not runKWinScript(matchOurWindowJs(
      "    const g = w.frameGeometry;\n" &
      "    print(\"" & GeomMarker & ":" & nonce & ":\"" &
        " + Math.round(g.x) + \":\" + Math.round(g.y)" &
        " + \":\" + Math.round(g.width) + \":\" + Math.round(g.height));\n")):
    return none(WindowGeometry)

  # KWin's print() reaches the journal asynchronously, so poll briefly
  # rather than guessing one fixed delay.
  for _ in 0 ..< ReadRetries:
    sleep(ReadRetryDelayMs)
    let output = runCmd(journal, ["--user", "--since", "-30s", "-o", "cat", "--no-pager"])
    for line in output.splitLines():
      let geom = parseGeomLine(line, nonce)
      if geom.isSome:
        return geom
  none(WindowGeometry)

randomize()
