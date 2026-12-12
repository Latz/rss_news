## Leak search on the loader threads: pages (textloader) and pictures (imageloader, with disk cache) from a local
## server, many jobs; private bytes and handles must stay flat after the warm-up.
## `nim c -r -d:release tests/bench_threads.nim [jobs]`
import std/[os, strutils, net, atomics, monotimes, times]
import winim/lean
import ../../../reader2/Windows/src/reader2/[textloader, imageloader]

type MemCounters = object
  cb, pageFaults: uint32
  peakWs, ws, peakPagedPool, pagedPool, peakNonPaged, nonPaged, pagefile, peakPagefile, privateUsage: uint
proc K32GetProcessMemoryInfo(process: HANDLE, counters: ptr MemCounters, cb: uint32): WINBOOL {.stdcall, dynlib: "kernel32", importc.}
proc GetProcessHandleCount(process: HANDLE, count: ptr DWORD): WINBOOL {.stdcall, dynlib: "kernel32", importc.}

proc sample(label: string) =
  var counters = MemCounters(cb: uint32(sizeof(MemCounters)))
  discard K32GetProcessMemoryInfo(GetCurrentProcess(), addr counters, counters.cb)
  var handles: DWORD
  discard GetProcessHandleCount(GetCurrentProcess(), addr handles)
  echo label.alignLeft(14), formatFloat(counters.privateUsage.float / 1048576, ffDecimal, 1).align(7), " MB  handles ", ($handles).align(4)

proc bmp(width, height: int): string =
  ## A 24-bit BMP (rows padded to 4 bytes), a gradient.
  let row = (width * 3 + 3) div 4 * 4
  let size = 54 + row * height
  proc le(value, bytes: int): string =
    for index in 0 ..< bytes: result.add char((value shr (8 * index)) and 0xFF)
  result = "BM" & le(size, 4) & le(0, 4) & le(54, 4) & le(40, 4) & le(width, 4) & le(height, 4) & le(1, 2) & le(24, 2) &
           le(0, 4) & le(row * height, 4) & le(2835, 4) & le(2835, 4) & le(0, 4) & le(0, 4)
  for y in 0 ..< height:
    for x in 0 ..< row:
      result.add char((x + y) and 0xFF)

let picture = bmp(800, 500)
var page = "<html><head><title>t</title></head><body><article><h1>Head</h1>"
for paragraph in 1 .. 40: page.add "<p>Paragraph " & $paragraph & " with <a href=\"/l" & $paragraph & "\">a link</a> and some words to make it long enough to count as article text.</p>"
page.add "<img src=\"/img/in-page.bmp\"></article></body></html>"

var
  serverSocket: net.Socket
  serverStop: Atomic[bool]
  serverThread: Thread[void]

proc serve() {.thread.} =
  {.cast(gcsafe).}:
    while not serverStop.load():
      var client: net.Socket
      try:
        serverSocket.accept(client)
        let request = client.recvLine(timeout = 2000)
        while true:
          let line = client.recvLine(timeout = 2000)
          if line.len == 0 or line == "\r\n": break
        let (kind, body) = if " /img/" in request: ("image/bmp", picture) else: ("text/html; charset=utf-8", page)
        client.send("HTTP/1.1 200 OK\r\nContent-Type: " & kind & "\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body)
      except CatchableError: discard
      finally:
        try: client.close() except CatchableError: discard

serverSocket = newSocket()
serverSocket.setSockOpt(OptReuseAddr, true)
serverSocket.bindAddr(Port(0), "127.0.0.1")
serverSocket.listen()
let port = int(serverSocket.getLocalAddr()[1])
createThread(serverThread, serve)

let jobs = if paramCount() > 0: parseInt(paramStr(1)) else: 2000
let cache = getTempDir() / ("feedmatrix_threads_" & $getCurrentProcessId())
setImageCache(cache)
let window = CreateWindowEx(0, "STATIC", "threads", 0, 0, 0, 10, 10, 0, 0, 0, nil)
const Batch = 50

proc waitFor(texts, images: int) =
  var gotTexts, gotImages = 0
  let started = getMonoTime()
  while gotTexts < texts or gotImages < images:
    for done in pollText():
      doAssert done.error.len == 0 and done.text.len > 1000, done.error
      inc gotTexts
    let (loaded, _) = pollImages(100)
    for done in loaded:
      doAssert not done.failed and (done.full.width == 800 or done.thumb.width == ThumbWidth)
      inc gotImages
    doAssert getMonoTime() - started < initDuration(seconds = 60), "loaders stalled"
    sleep(2)

sample "start"
var done = 0
while done < jobs:
  for index in done ..< done + Batch:
    queueText(window, int64(index + 1), "http://127.0.0.1:" & $port & "/page/" & $index)
    queueImage(window, "http://127.0.0.1:" & $port & "/img/" & $index & ".bmp", thumb = index mod 4 == 0)
  waitFor(Batch, Batch)
  done += Batch
  if done mod 250 == 0: sample "jobs " & $done
serverStop.store(true)
removeDir(cache)
