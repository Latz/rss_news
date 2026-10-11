## In-memory event log shown by the feed log window (Settings > Advanced >
## Debug...). Each entry gets a timestamp; the newest MaxLines are kept.
## Standalone (no UI imports), so any module can log.

import std/[times, deques, strutils, locks]

const MaxLines* = 1000

var
  gLines: Deque[string]
  gLock: Lock

initLock(gLock)

proc logEvent*(msg: string) =
  ## Appends "YYYY-MM-DD HH:mm:ss  msg" (line breaks in msg are flattened).
  let line = now().format("yyyy-MM-dd HH:mm:ss") & "  " &
             msg.replace("\r\n", " ").replace('\n', ' ')
  withLock gLock:
    gLines.addLast(line)
    while gLines.len > MaxLines: gLines.popFirst()

proc getLogText*(): string =
  ## All lines, CRLF-separated (for a Win32 edit control).
  withLock gLock:
    for line in gLines:
      result.add(line & "\r\n")

proc clearLog*() =
  withLock gLock:
    gLines.clear()
