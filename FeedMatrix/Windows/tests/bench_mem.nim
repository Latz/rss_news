## Private memory of the big parts: lists at many feeds, DirectWrite layouts, picture bitmaps.
## `nim c -r -d:release tests/bench_mem.nim [feeds]`
##
## Input:  the number of feeds (default 5000).
## Output: the private memory after each step on the console.
import std/[os, strutils]
import winim/lean
import ../../common/src/feedmatrix/app/app
import ../../common/src/feedmatrix/model/model
import gfx, win
import queries/queries, benchstore, procusage

var last = privateMb()
proc step(label: string) =
  ## Prints the memory in use and how much was added since the last step.
  ## Input:  label: what was done
  ## Output: one line on the console, `last`
  let now = privateMb()
  echo label.alignLeft(40), formatFloat(now, ffDecimal, 1), " MB  (+", formatFloat(now - last, ffDecimal, 1), ")"
  last = now

step "start"
let feedsWanted = if paramCount() > 0: parseInt(paramStr(1)) else: 5000
let dir = getTempDir() / ("feedmatrix_benchmem_" & $getCurrentProcessId())
let benchDb = openBenchStore(dir, feedsWanted, "a headline of usual length, story number $1")
step "db filled (" & $feedsWanted & " feeds)"
hwnd = CreateWindowEx(0, "STATIC", "bench", 0, 0, 0, 1600, 1000, 0, 0, 0, nil)
appInit(benchDb, dir, dir / "feedstate.json")
reloadCounts()
rebuildView()
step "appInit + reloadCounts + rebuildView"

doAssert d2dPreload() and gfxInit(hwnd, "Consolas", 15) and gfxEnsureTarget()
gfxBegin(); clear(col(0)); discard gfxEnd()
step "render target 1600x1000"
for batch in 1 .. 4:
  gfxBegin()
  for index in (batch - 1) * 1000 ..< batch * 1000:
    text(0, 0, "a headline of usual length, around seventy characters long, row " & $index, col(0xffffff))
  discard gfxEnd()
  step "layouts " & $(batch * 1000)
gfxFont("Consolas", 15)   # clears the layout cache
step "layout cache cleared"

var pixels = newSeq[uint32](1000 * 700)
var made: seq[pointer]
for _ in 1 .. 10: made.add gfxBitmap(addr pixels[0], 1000, 700)
step "10 bitmaps 1000x700 (pixels 2.7 MB kept)"
for bitmap in made: releaseBitmap(bitmap)
step "bitmaps released"
gfxBegin(); clear(col(0)); discard gfxEnd()
step "after one frame"
made.setLen 0
for _ in 1 .. 10: made.add gfxBitmap(addr pixels[0], 1000, 700)
step "10 bitmaps again (reuse of freed room?)"
for bitmap in made: releaseBitmap(bitmap)
pixels = @[]
step "released, pixels freed"

