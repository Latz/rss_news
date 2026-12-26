# winsys

Small Windows helpers shared by the feed programs (MidashiGawa, Newsboard, NewsRadar, ...):

- `systemUsesDark()` - registry `AppsUseLightTheme` (light when unreadable)
- `WmFetchDone` and `wakeWindow(context)` - tell the main window that a background fetch has results
  (has the shape of feedcore's `NotifyProc`: `fetchAllAsync(.., wakeWindow, int(hwnd))`)
- `setWindowTopmost(hwnd, on)`, `trackMouseLeave(hwnd)`, `workAreaOf(hwnd, area)`
- `openInShell(target)` - opens an address or file with its registered program
- `registerWindowClass(name, wndProc, style, background, icon)` - true when the class is usable
  (also if it already existed), false on a real failure

`winshell` (own module) declares the parts of `commdlg.h`, `commctrl.h`, `shellapi.h`, `dwmapi.h` and `objbase.h` the programs use. Import it
instead of `winim/shell`, `winim/inc/shellapi`, `commdlg`, `commctrl`, `dwmapi`, `uxtheme` or `objbase`: those make every build much slower (see the module).

The module does not re-export winim; callers `import winim/lean` themselves.

Found by the apps through `--path:"../../../common/Windows/winsys/src"`.

Tests: `nimble test` in this directory.
