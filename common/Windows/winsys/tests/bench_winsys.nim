## Micro-benchmarks for winsys. Not part of `nimble test` (no test_ prefix).
## Run: nim c -r -d:release --path:src tests/bench_winsys.nim
import std/[monotimes, times, strutils, algorithm]
import winim/lean
import winsys

const Rounds = 7   # the median of the rounds is reported

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc drain(hwnd: HWND) =
  var msg: MSG
  while PeekMessageW(addr msg, hwnd, 0, 0, PM_REMOVE) != 0: discard

template bench(name: string, iterations: int, body: untyped) =
  ## Runs `body` `iterations` times per round and prints the median ns/call.
  var perCall: seq[float]
  for round in 0 ..< Rounds:
    let start = getMonoTime()
    for i {.inject.} in 0 ..< iterations:
      body
    perCall.add float((getMonoTime() - start).inNanoseconds) / float(iterations)
  perCall.sort()
  let median = perCall[Rounds div 2]
  echo alignLeft(name, 44), " ", align(formatFloat(median, ffDecimal, 1), 12), " ns/call  (",
       align($int(1e9 / median), 12), " calls/s)"

echo "winsys benchmarks (median of ", Rounds, " rounds)"

bench "systemUsesDark", 20_000:
  discard systemUsesDark()

block:
  let hwnd = CreateWindowExW(DWORD(WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE), "STATIC", "winsys-bench",
                             DWORD(WS_POPUP or WS_VISIBLE), -32000, -32000, 10, 10, 0, 0, GetModuleHandleW(nil), nil)
  doAssert hwnd != 0

  var area: RECT
  bench "workAreaOf", 50_000:
    discard workAreaOf(hwnd, area)

  bench "setWindowTopmost (on, off)", 5_000:
    setWindowTopmost(hwnd, true)
    setWindowTopmost(hwnd, false)

  bench "trackMouseLeave", 50_000:
    trackMouseLeave(hwnd)

  discard DestroyWindow(hwnd)

block:
  doAssert registerWindowClass("WinsysBenchClass", wndProc)
  bench "registerWindowClass (already registered)", 20_000:
    discard registerWindowClass("WinsysBenchClass", wndProc)

  # The queue holds ~10000 posted messages, so every 1000th call drains it.
  # The drain is part of the timing: the figure is post + receive per call.
  let hwnd = CreateWindowExW(0, "WinsysBenchClass", "winsys-bench-wake", 0, 0, 0, 0, 0,
                             HWND_MESSAGE, 0, GetModuleHandleW(nil), nil)
  doAssert hwnd != 0
  bench "wakeWindow (post + drain, batches of 1000)", 1_000:
    wakeWindow(int(hwnd))
    if i == 999: drain(hwnd)
  discard DestroyWindow(hwnd)
  discard UnregisterClassW("WinsysBenchClass", GetModuleHandleW(nil))
