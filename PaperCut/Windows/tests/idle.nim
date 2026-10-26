## Baseline: a bare Win32 window with an idle message loop (no D2D/DWrite/COM), for comparing idle CPU.
import winim/lean
import std/[monotimes, times]
let t0 = getMonoTime()

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if msg == WM_DESTROY: PostQuitMessage(0)
  DefWindowProcW(hwnd, msg, wParam, lParam)

var wc: WNDCLASSEXW
wc.cbSize = UINT sizeof(WNDCLASSEXW)
wc.lpfnWndProc = wndProc
wc.hInstance = GetModuleHandleW(nil)
wc.hCursor = LoadCursor(0, IDC_ARROW)
wc.lpszClassName = L"IdleWnd"
RegisterClassExW(addr wc)
let h = CreateWindowExW(0, wc.lpszClassName, L"idle", WS_OVERLAPPEDWINDOW, 100, 100, 1360, 880, 0, 0, wc.hInstance, nil)
let t1 = getMonoTime()
ShowWindow(h, SW_SHOW)
UpdateWindow(h)
let t2 = getMonoTime()
writeFile("C:/temp/pc/idle-timing.txt", "create " & $((t1 - t0).inMicroseconds div 1000) & " ms, show+update " & $((t2 - t1).inMicroseconds div 1000) & " ms")
var m: MSG
while GetMessageW(addr m, 0, 0, 0) > 0:
  TranslateMessage(addr m)
  DispatchMessageW(addr m)
