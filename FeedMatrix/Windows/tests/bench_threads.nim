## Leak search on the loader threads: pages (textloader) and pictures (imageloader, with disk cache) from a local
## server, many jobs; private bytes and handles must stay flat after the warm-up.
## `nim c -r -d:release tests/bench_threads.nim [jobs]`
##
## Input:  the number of jobs.
## Output: memory and handles at intervals on the console.
import std/[os, strutils, net, atomics, monotimes, times]
import winim/lean
import ../../../reader2/Windows/src/reader2/[textloader, imageloader]
import procusage

proc sample(label: string) =
  ## Prints memory and handles.
  ## Input:  label: the moment
  ## Output: one line on the console
  echo label.alignLeft(14), usageText()

proc bmp(width, height: int): string =
  ## A 24-bit BMP (rows padded to 4 bytes), a gradient.
  ## Input:  width, height: its size
  ## Output: the file's bytes
  let row = (width * 3 + 3) div 4 * 4
  let size = 54 + row * height
  proc le(value, bytes: int): string =
    ## A number as little-endian bytes.
    ## Input:  value: the number; bytes: how many
    ## Output: the bytes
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

type ServerArgs = tuple[listener: net.Socket, picture, page: string]

var
  serverSocket: net.Socket
  serverStop: Atomic[bool]
  serverThread: Thread[ServerArgs]

proc serve(args: ServerArgs) {.thread.} =
  ## The thread of the test server: answers every request with the picture or the page.
  ## Input:  args: the listening socket, the page and the picture
  ## Output: the answers, until serverStop is set
  while not serverStop.load():
    var client: net.Socket
    try:
      args.listener.accept(client)
      let request = client.recvLine(timeout = 2000)
      while true:
        let line = client.recvLine(timeout = 2000)
        if line.len == 0 or line == "\r\n": break
      let (kind, body) = if " /img/" in request: ("image/bmp", args.picture) else: ("text/html; charset=utf-8", args.page)
      client.send("HTTP/1.1 200 OK\r\nContent-Type: " & kind & "\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body)
    except CatchableError: discard
    finally:
      try: client.close() except CatchableError: discard

serverSocket = newSocket()
serverSocket.setSockOpt(OptReuseAddr, true)
serverSocket.bindAddr(Port(0), "127.0.0.1")
serverSocket.listen()
let port = int(serverSocket.getLocalAddr()[1])
createThread(serverThread, serve, (serverSocket, picture, page))

let jobs = if paramCount() > 0: parseInt(paramStr(1)) else: 2000
let cache = getTempDir() / ("feedmatrix_threads_" & $getCurrentProcessId())
setImageCache(cache)
let window = CreateWindowEx(0, "STATIC", "threads", 0, 0, 0, 10, 10, 0, 0, 0, nil)
const Batch = 50

proc waitFor(texts, images: int) =
  ## Waits until the loaders have delivered, and checks what they bring.
  ## Input:  texts, images: how many of each to wait for
  ## Output: returns when all are there; fails after 60 s or for a wrong result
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
