## Leak search: the user's round (source change, headlines, READ, marks, counts, pictures, new render target, search)
## many times over; private bytes, handles, GDI and USER objects must stay flat after the warm-up.
## `nim c -r -d:release tests/bench_soak.nim [cycles]`
import std/[os, strutils, sets, tables]
import winim/lean
include ../../common/src/feedmatrix/app
import queries, fulltext
from glassui/imguilite import Pixels

type MemCounters = object
  cb, pageFaults: uint32
  peakWs, ws, peakPagedPool, pagedPool, peakNonPaged, nonPaged, pagefile, peakPagefile, privateUsage: uint
proc K32GetProcessMemoryInfo(process: HANDLE, counters: ptr MemCounters, cb: uint32): WINBOOL {.stdcall, dynlib: "kernel32", importc.}
proc GetGuiResources(process: HANDLE, flags: DWORD): DWORD {.stdcall, dynlib: "user32", importc.}
proc GetProcessHandleCount(process: HANDLE, count: ptr DWORD): WINBOOL {.stdcall, dynlib: "kernel32", importc.}

proc sample(label: string) =
  var counters = MemCounters(cb: uint32(sizeof(MemCounters)))
  discard K32GetProcessMemoryInfo(GetCurrentProcess(), addr counters, counters.cb)
  var handles: DWORD
  discard GetProcessHandleCount(GetCurrentProcess(), addr handles)
  echo label.alignLeft(14), formatFloat(counters.privateUsage.float / 1048576, ffDecimal, 1).align(7), " MB  handles ", ($handles).align(4),
       "  GDI ", ($GetGuiResources(GetCurrentProcess(), 0)).align(3), "  USER ", ($GetGuiResources(GetCurrentProcess(), 1)).align(3),
       "  decoded ", decoded.len, "  undo ", undoLog.len, "  requested ", requested.len

let cycles = if paramCount() > 0: parseInt(paramStr(1)) else: 5000
let dir = getTempDir() / ("feedmatrix_soak_" & $getCurrentProcessId())
createDir(dir)
let soakDb = openStore(dir / "feedmatrix.db")
soakDb.exec("BEGIN")
let folder = soakDb.addFolder("Folder", 0)
for feedNumber in 1 .. 2000:
  let feed = soakDb.addFeed("https://f" & $feedNumber & ".example/rss", "Feed " & $feedNumber, (if feedNumber mod 3 == 0: folder else: 0))
  for storyNumber in 1 .. 20:
    soakDb.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feed & ", 'g" & $storyNumber &
                "', 'title " & $storyNumber & " of feed " & $feedNumber & "', " & $(1_700_000_000 + feedNumber * 20 + storyNumber) &
                ", 'paragraph one of the story text\nparagraph two with more words in it " & $storyNumber & "')")
soakDb.exec("COMMIT")
soakDb.ensureCache()
hwnd = CreateWindowEx(0, "STATIC", "soak", 0, 0, 0, 1600, 1000, 0, 0, 0, nil)
doAssert d2dPreload() and gfxInit(cast[pointer](hwnd), "Consolas", 15)
appInit(soakDb, dir, dir / "feedstate.json")
reloadCounts()
rebuildView()
appRender()
sample "start"

var pixels = Pixels(width: 600, height: 400, data: newString(600 * 400 * 4))
for cycle in 1 .. cycles:
  # another source: ALL, STARRED, the folder, feeds
  selectedNavIndex = cycle mod min(nav.len, 40)
  focus = pStories
  rebuildView()
  for step in 0 ..< 20:
    selectedStoryIndex = step mod max(1, view.len)
    picked = true
    appRender()                       # syncRead, READ lines, drawing (layouts)
  markRead(3, false); markRead(3, true)
  reloadCounts()
  recomputeHeat()
  # pictures: two new ones per cycle, uploaded, then dropped by the next selection
  for index in 0 .. 1:
    let url = "https://img.invalid/" & $cycle & "-" & $index & ".png"
    decoded[url] = pixels
    requestPicture(url, 0)            # decoded already: only marked as wanted, the loader is not asked
    discard bitmapFor(url)
  beginPictures()
  beginPictures()
  if cycle mod 200 == 0:
    gfxDropTarget()                   # device lost / new target
    query = "title 7"
    rebuildView()
    appRender()
    query = ""
    rebuildView()
  if cycle mod 500 == 0: sample "cycle " & $cycle
