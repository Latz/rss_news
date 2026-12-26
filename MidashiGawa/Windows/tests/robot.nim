## Drives modal Win32 dialogs from a helper thread: waits for a window class to
## appear, then sends it window messages (set text, click, select, ...). The
## dialog under test blocks the test thread in its own message loop, so this
## is the only way to script it.

import std/[os, monotimes, times]
import winim/lean
import winim/inc/commctrl
import midashigawa/tickerlayout   # only for toUtf16Z

type
  Op* = enum
    opSetText     ## WM_SETTEXT on control `id`
    opClick       ## BN_CLICKED for control `id` (buttons, switches)
    opCommand     ## WM_COMMAND `id` to the window itself (IDOK / IDCANCEL)
    opCombo       ## select item `n` of combo box `id`
    opSelectRow   ## select row `n` of the list view `id`
    opCheckRow    ## set the checkbox of row `n` of list view `id` to `n2` (0/1)
    opWaitCell    ## wait until cell (row n, column 3) of list view `id` is no longer "Testing..."/"Untested"
    opSleep       ## sleep `n` ms
    opClose       ## WM_CLOSE
    opKeyDown     ## WM_KEYDOWN with virtual-key code `n` on control `id`
    opCheckHitTest ## logs a mismatch if the dialog's topmost child at control `id`'s
                    ## center is not that same control (a
                    ## sibling drawn on top would silently eat its clicks)

  Step* = object
    cls*: string
    op*: Op
    id*: int
    text*: string
    n*: int
    n2*: int

var
  gSteps: seq[Step]
  gThread: Thread[void]
  gLog*: seq[string]

proc step*(cls: string, operation: Op, id = 0, text = "", n = 0, n2 = 0): Step =
  Step(cls: cls, op: operation, id: id, text: text, n: n, n2: n2)

proc findWindow(cls: string, timeoutMs = 8000): HWND =
  let until = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while getMonoTime() < until:
    let h = FindWindowW(newWideCString(cls), nil)
    if h != 0: return h
    sleep(20)

proc cellText(list: HWND, row: int): string =
  var buf: array[128, WCHAR]
  var item: LVITEMW
  item.iSubItem = 3
  item.pszText = cast[LPWSTR](addr buf[0])
  item.cchTextMax = 127
  discard SendMessageW(list, 0x1073, WPARAM(row), cast[LPARAM](addr item))   # LVM_GETITEMTEXTW
  $cast[WideCString](addr buf[0])

proc runSteps() {.thread.} =
  {.cast(gcsafe).}:
    var last: HWND
    for step in gSteps:
      if step.op == opSleep:
        sleep(step.n); continue
      let win = findWindow(step.cls)
      if win != last:          # a window that just appeared may still be inside its WM_CREATE:
        sleep(200)             # give it time to finish populating before we change anything
        last = win
      if win == 0:
        gLog.add("window not found: " & step.cls)
        # never leave a modal loop hanging: close whatever is open
        for round in 0 .. 3:
          for cls in ["#32770", "DTFeedEdit", "DTFeeds", "DTAdvanced"]:
            let w = FindWindowW(newWideCString(cls), nil)
            if w != 0: discard SendMessageW(w, WM_CLOSE, 0, 0)
          sleep(100)
        return
      let child = if step.id != 0: GetDlgItem(win, int32(step.id)) else: HWND(0)
      case step.op
      of opSetText:
        let w = newWideCString(step.text)
        discard SendMessageW(child, WM_SETTEXT, 0, cast[LPARAM](unsafeAddr w[0]))
      of opClick:      # posted: the handler may open a modal dialog and would block a SendMessage
        discard PostMessageW(win, WM_COMMAND, MAKEWPARAM(step.id, BN_CLICKED), cast[LPARAM](child))
        sleep(80)
      of opCommand:
        discard PostMessageW(win, WM_COMMAND, WPARAM(step.id), 0)
        sleep(80)
      of opCombo:
        discard SendMessageW(child, CB_SETCURSEL, WPARAM(step.n), 0)
        discard PostMessageW(win, WM_COMMAND, MAKEWPARAM(step.id, CBN_SELCHANGE), cast[LPARAM](child))
        sleep(80)
      of opSelectRow:
        var item: LVITEMW
        item.stateMask = 0x3; item.state = 0x3                      # LVIS_FOCUSED or LVIS_SELECTED
        discard SendMessageW(child, 0x102B, WPARAM(step.n), cast[LPARAM](addr item))   # LVM_SETITEMSTATE
      of opCheckRow:
        var item: LVITEMW
        item.stateMask = 0xF000
        item.state = UINT((if step.n2 != 0: 2 else: 1) shl 12)
        discard SendMessageW(child, 0x102B, WPARAM(step.n), cast[LPARAM](addr item))
      of opWaitCell:
        let until = getMonoTime() + initDuration(seconds = 15)
        while getMonoTime() < until:
          let text = cellText(child, step.n)
          if text != "Testing..." and text != "Untested": break
          sleep(40)
      of opClose:
        discard PostMessageW(win, WM_CLOSE, 0, 0)
        sleep(80)
      of opKeyDown:
        discard PostMessageW(child, WM_KEYDOWN, WPARAM(step.n), 0)
        sleep(80)
      of opCheckHitTest:
        var rect: RECT
        discard GetWindowRect(child, addr rect)
        var point: POINT
        point.x = (rect.left + rect.right) div 2
        point.y = (rect.top + rect.bottom) div 2
        # only the dialog's own children in their Z-order: WindowFromPoint also sees other programs' windows, and
        # Windows does not let a background process bring its dialog in front of them
        discard ScreenToClient(win, addr point)
        let hit = ChildWindowFromPointEx(win, point, CWP_SKIPINVISIBLE or CWP_SKIPDISABLED)
        if hit != child:
          var hitClass: array[64, WCHAR]
          discard GetClassNameW(hit, cast[LPWSTR](addr hitClass[0]), 63)
          gLog.add("hit-test mismatch for control " & $step.id & ": got " & $hit &
                    " class=" & $cast[WideCString](addr hitClass[0]) & ", want " & $child)
      of opSleep: discard

proc startRobot*(steps: seq[Step]) =
  gSteps = steps
  gLog.setLen(0)
  createThread(gThread, runSteps)

proc finishRobot*() =
  joinThread(gThread)
