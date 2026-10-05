# winsys

Small Windows helpers shared by MidashiGawa (Windows) and Newsboard:

- `systemUsesDark()` - registry `AppsUseLightTheme`
- `WmFetchDone` and `wakeWindow(context)` - tell the main window that a background fetch has results
  (has the shape of feedcore's `NotifyProc`: `fetchAllAsync(.., wakeWindow, int(hwnd))`)
- `setWindowTopmost(hwnd, on)`, `trackMouseLeave(hwnd)`, `workAreaOf(hwnd, area)`
- `registerWindowClass(name, wndProc, style, background, icon)`

Found by the apps through `--path:"../../../common/Windows/winsys/src"`.
