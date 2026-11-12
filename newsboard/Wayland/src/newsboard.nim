## Newsboard (Wayland) entry point: the Qt window and the desktop actions, around the shared controller.

import controller
import newsboard/platform_wayland
import ui/dialogkit
import newsboard/ui/[app_qt, dialogs_qt]

proc main() =
  installLoopHooks()   # a second start hands over to the running board and ends here
  let ops = AppOps(
    langDirs: langDirs(),
    createWindow: createMainWindow,
    pumpFrame: pumpFrame,
    windowRect: windowRect,
    setAlwaysOnTop: setAlwaysOnTop,
    openFile: openPath,
    showSettings: proc (services: SettingsServices) = showSettingsDialog(windowWidget(), services),
    closeWindow: quitLoop,
    runLoop: runLoop)
  runApp(ops)
  finish()

when isMainModule:
  main()
