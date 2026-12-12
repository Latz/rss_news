## Where a program's window is, and putting it there, on KDE Plasma (Wayland): a Wayland client never learns its own
## position and cannot move or raise itself. KWin runs scripts over D-Bus, and a script has that privileged access --
## the approach of InfoDrift's kwinbridge.nim. Here the scripts are loaded through the program's own sd-bus connection
## (dbus.nim), and answers come back by the script calling the program's own D-Bus object (callDBus -> <appId>.Geometry
## with "x:y:width:height") instead of a line grepped from the journal.
## The window is found by its app id (= desktop file name = KWin's resourceClass) and our process id.
## Call `setAppId` first. Everything is a no-op without KWin.
import std/[os, strutils, options, random]
import dbus

type WindowGeometry* = object
  x*, y*, width*, height*: int
  areaKnown*: bool                     ## the work area (screen minus panels) came with the answer
  areaX*, areaY*, areaWidth*, areaHeight*: int

var
  appId* = ""                 ## e.g. "de.latz.feedmatrix": the Wayland app id, the D-Bus name and interface
  objectPath* = ""            ## "/de/latz/feedmatrix"

proc setAppId*(id: string) =
  appId = id
  objectPath = "/" & id.replace('.', '/')

proc pluginName(kind: string): string = appId.split('.')[^1] & "-" & kind
proc placementPlugin*(): string = pluginName("placement")
proc watcherPlugin*(): string = pluginName("geometry")

proc kwinAvailable*(): bool =
  ## True when KWin's scripting service answers.
  call("org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting", "isScriptLoaded", [str"probe"], 1000).ok

proc scriptPath(name: string): string =
  getEnv("XDG_RUNTIME_DIR", getTempDir()) / (name & ".js")

proc unloadScript*(plugin: string) =
  discard call("org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting", "unloadScript", [str plugin], 1000)

proc loadScript(script, plugin: string): bool =
  ## Writes the script and starts it inside KWin; it stays loaded (its signal handlers keep working) until
  ## unloadScript(plugin).
  let path = scriptPath(plugin)
  try: writeFile(path, script)
  except CatchableError: return false
  unloadScript(plugin)                # a stale one may survive a crash
  let loaded = call("org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting", "loadScript", [str path, str plugin], 2000)
  if not loaded.ok: return false
  call("org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting", "start", [], 2000).ok

proc runScript(script: string): bool =
  ## Runs `script` once and unloads it again (a fresh plugin name per call).
  let plugin = pluginName("helper-" & $rand(1_000_000))
  result = loadScript(script, plugin)
  if result: unloadScript(plugin)

proc ours*(w = "w"): string =
  ## The JS condition "this is our window" for the window variable `w`.
  w & ".resourceClass == \"" & appId & "\" && " & w & ".pid == " & $getCurrentProcessId()

proc forOurWindow*(body: string): string =
  ## `body` for our own window (`w` inside it).
  "for (const w of workspace.windowList()) {\n" &
  "  if (" & ours() & ") {\n" & body & "\n  }\n" &
  "}\n"

proc placeJs*(x, y: int): string =
  "    const g = w.frameGeometry;\n" &
  "    w.frameGeometry = { x: " & $x & ", y: " & $y & ", width: g.width, height: g.height };"

proc reportJs*(w = "w", withArea = false): string =
  ## Calls our object back with "x:y:width:height" (a string: KWin turns JS numbers into doubles or ints);
  ## `withArea` appends ":x:y:width:height" of the work area the window is on (its screen without the panels).
  let rect = proc (r: string): string =
    "Math.round(" & r & ".x) + \":\" + Math.round(" & r & ".y) + \":\" + Math.round(" & r & ".width) + \":\" + " &
    "Math.round(" & r & ".height)"
  "    callDBus(\"" & appId & "\", \"" & objectPath & "\", \"" & appId & "\", \"Geometry\", " & rect(w & ".frameGeometry") &
    (if withArea: " + \":\" + " & rect("workspace.clientArea(KWin.MaximizeArea, " & w & ")") else: "") & ");"

proc parseGeometry*(text: string): Option[WindowGeometry] =
  ## "x:y:width:height", optionally followed by the work area's ":x:y:width:height".
  let parts = text.split(':')
  if parts.len != 4 and parts.len != 8: return none(WindowGeometry)
  try:
    var geometry = WindowGeometry(x: parseInt(parts[0]), y: parseInt(parts[1]), width: parseInt(parts[2]),
                                  height: parseInt(parts[3]))
    if parts.len == 8:
      (geometry.areaX, geometry.areaY) = (parseInt(parts[4]), parseInt(parts[5]))
      (geometry.areaWidth, geometry.areaHeight) = (parseInt(parts[6]), parseInt(parts[7]))
      geometry.areaKnown = true
    some(geometry)
  except ValueError: none(WindowGeometry)

proc installPlacementWatcher*(x, y: int): bool {.discardable.} =
  ## Places our window the moment KWin maps it (installed before show(): placing it afterwards would show it first
  ## where KWin's own policy put it). Unload with unloadScript(placementPlugin()) once the window is up, else it would
  ## pull the window back after every remap.
  loadScript("function place(w) {\n" &
             "  if (w && " & ours() & ") {\n" & placeJs(x, y) & "\n  }\n" &
             "}\n" &
             "workspace.windowAdded.connect(place);\n" &
             "for (const w of workspace.windowList()) place(w);\n", placementPlugin())

proc installGeometryWatcher*(withArea = false): bool {.discardable.} =
  ## Reports our window's frame geometry (Geometry on our object) whenever the user has finished moving or resizing
  ## it -- what WM_EXITSIZEMOVE is on Windows. Stays loaded; unload with unloadScript(watcherPlugin()) on quit.
  loadScript("function watch(w) {\n" &
             "  if (!w || !(" & ours() & ")) return;\n" &
             "  w.interactiveMoveResizeFinished.connect(function () {\n" & reportJs(withArea = withArea) & "\n  });\n" &
             "}\n" &
             "workspace.windowAdded.connect(watch);\n" &
             "for (const w of workspace.windowList()) watch(w);\n", watcherPlugin())

proc requestGeometry*(withArea = false): bool =
  ## Asks KWin for our window's frame geometry; the answer arrives as a call of Geometry on our object.
  runScript(forOurWindow(reportJs(withArea = withArea)))

proc activateWindow*(): bool {.discardable.} =
  ## Raises and focuses our window through KWin (when the xdg-activation token was missing or refused).
  runScript(forOurWindow("    workspace.activeWindow = w;"))

proc setKeepAbove*(enabled: bool): bool {.discardable.} =
  ## "Always on top": Qt's WindowStaysOnTopHint has no effect for a Wayland client, KWin's keepAbove does.
  runScript(forOurWindow("    w.keepAbove = " & $enabled & ";"))

proc setSkipTaskbar*(enabled: bool): bool {.discardable.} =
  ## Hides the window from the task manager (e.g. while it lives in the system tray).
  runScript(forOurWindow("    w.skipTaskbar = " & $enabled & ";"))

proc setToolWindow*(keepAbove: bool): bool {.discardable.} =
  ## A desktop widget (Windows: WS_EX_TOOLWINDOW): not in the task manager, the window switcher or the pager;
  ## `keepAbove` as asked. One script for all four, run once the window is mapped.
  runScript(forOurWindow("    w.skipTaskbar = true;\n    w.skipSwitcher = true;\n    w.skipPager = true;\n" &
                         "    w.keepAbove = " & $keepAbove & ";"))

randomize()
