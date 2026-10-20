## In-memory event log for the "Debug" window: the last MaxLogLines events, each with a timestamp.
## Single-threaded (written from the UI thread's message handlers only).

import std/[times, strutils]

const MaxLogLines* = 200

var gLines: seq[string]

proc logEvent*(text: string) =
  ## Appends "HH:mm:ss  text"; an immediate repeat of the same text is dropped (the status line is refreshed often).
  let message = text.strip().replace('\n', ' ')
  if message.len == 0: return
  if gLines.len > 0 and gLines[^1].endsWith("  " & message): return
  gLines.add(now().format("HH:mm:ss") & "  " & message)
  if gLines.len > MaxLogLines: gLines.delete(0)

proc logLines*(): seq[string] = gLines
