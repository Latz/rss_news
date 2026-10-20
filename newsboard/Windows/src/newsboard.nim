## Newsboard (Windows) entry point: the Win32 window and the OS actions, around the shared controller.

import std/os
import winim/lean
import winim/shell
import controller
import newsboard/platform_win
import ui/dialogkit
import newsboard/ui/[app, settingsdialog]

proc openInEditor(path: string) =
  discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString("notepad.exe"),
                        newWideCString("\"" & path & "\""), nil, SW_SHOWNORMAL)

proc runMessageLoop() =
  var msg: MSG
  while GetMessageW(addr msg, 0, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)

proc main() =
  installPlatform()
  var ops = AppOps(
    langDirs: @[getAppDir() / "lang"],
    createWindow: proc (x, y, width, height: int, onTop: bool, opacityPct: int) =
      let hwnd = createMainWindow(x.int32, y.int32, width.int32, height.int32, onTop, opacityPct)
      discard UpdateWindow(hwnd),
    pumpFrame: pumpFrame,
    windowRect: windowRect,
    setAlwaysOnTop: setAlwaysOnTop,
    openFile: openInEditor,
    showSettings: proc (services: SettingsServices) = showSettingsDialog(windowHandle(), services),
    closeWindow: proc () = discard DestroyWindow(windowHandle()),
    runLoop: runMessageLoop)
  runApp(ops)

when isMainModule:
  main()
