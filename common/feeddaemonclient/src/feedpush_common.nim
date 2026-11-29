## What the Linux and the Windows push have in common: the connect and back-off times, and the SSE line scanner.
import std/strutils

const
  ConnectTimeoutMs* = 3000
  FirstBackoffMs* = 5_000'i64
  MaxBackoffMs* = 300_000'i64

proc scanEvents*(pending: var string, chunk: string, latestId: var int64): bool =
  ## Takes received SSE bytes; true if a complete line announced new articles. A partial last line waits in
  ## `pending`; `id:` lines move `latestId` (where a reconnect resumes).
  pending.add(chunk)
  var start = 0
  while true:
    let lineEnd = pending.find('\n', start)
    if lineEnd < 0: break
    let line = pending[start ..< lineEnd].strip()
    if line.startsWith("id:"):
      try: latestId = max(latestId, parseBiggestInt(line[3 .. ^1].strip()))
      except ValueError: discard
    elif "new_articles" in line: result = true
    start = lineEnd + 1
  pending = pending[start .. ^1]
  if pending.len > 65536: pending.setLen(0)    # the daemon never sends a line that long
