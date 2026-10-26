## ENTITYMESH_TRACE=1: stage times and a frame-time breakdown, appended to <temp dir>/entitymesh_trace.txt
## (times are milliseconds since the program started).
import std/[os, monotimes, times, strutils]

let
  traceOn* = existsEnv("ENTITYMESH_TRACE")
  startedAt = getMonoTime()

var
  lapAt: MonoTime
  lapSum*: array[10, float]
const lapNames* = ["clear", "edges", "nodes", "labels", "sort", "panel/tip", "endDraw", "place", "tick", "present"]

proc nowMs*(): int64 = (getMonoTime() - startedAt).inMilliseconds

proc stage*(name: string) =
  if not traceOn: return
  let file = open(getTempDir() / "entitymesh_trace.txt", fmAppend)
  file.writeLine($nowMs() & " ms  " & name)
  file.close()

proc lap*(slot: int) =
  ## Accumulates the time since the previous lap() into `slot` (slot < 0 only starts the clock).
  if not traceOn: return
  let now = getMonoTime()
  if slot >= 0: lapSum[slot] += float((now - lapAt).inNanoseconds) / 1_000_000
  lapAt = now
