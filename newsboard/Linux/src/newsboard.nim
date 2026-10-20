## Newsboard (Linux) entry point: the GTK 4 window and the desktop actions, around the shared controller.

import controller
import newsboard/platform_linux
import ui/dialogkit
import newsboard/ui/[app_gtk, dialogs_gtk]
proc main() =
  installLoopHooks()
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

when isMainModule:
  main()
