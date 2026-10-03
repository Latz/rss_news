## Downloads the hero's article image on a worker thread and caches the raw file in
## %APPDATA%\newsboard\images. Decoding happens elsewhere (gpu.decodeImageFile, WIC); this module
## only hands back the path of a cached file that looks like a JPEG/PNG/GIF/BMP.
## Same pattern as aithread.nim: one request in flight, result via a channel plus a posted message.

import std/[os, hashes, strutils, algorithm, times]
from winim/lean import HWND, UINT, PostMessageW
import ../config, ../atomicwrite
import ./winhttp

const
  MaxImageBytes* = 3_000_000
  MaxCachedImages* = 60
  ImageTimeoutMs = 15_000

type
  ImageResult* = object
    url*: string
    path*: string    # cached file; "" when the download failed or was not an image

  ImageArgs = object
    url: string
    notifyHwnd: HWND
    notifyMsg: UINT

proc imageCacheDir*(): string = dataDir() / "images"

proc imageCachePath*(url: string): string =
  imageCacheDir() / (toHex(int64(hash(url)), 16) & ".img")

proc looksLikeImage*(data: string): bool =
  ## Magic bytes of the formats WIC decodes out of the box: JPEG, PNG, GIF, BMP.
  data.len > 12 and
    ((data[0] == '\xFF' and data[1] == '\xD8') or
     data.startsWith("\x89PNG") or data.startsWith("GIF8") or data.startsWith("BM"))

proc pruneImageCache*(keep: int = MaxCachedImages) =
  ## Deletes the oldest cached images beyond `keep`.
  var files: seq[tuple[time: int64, path: string]]
  try:
    for kind, path in walkDir(imageCacheDir()):
      if kind == pcFile: files.add((getLastModificationTime(path).toUnix, path))
    files.sort(proc(first, second: tuple[time: int64, path: string]): int = cmp(second.time, first.time))
    for index in keep ..< files.len: removeFile(files[index].path)
  except CatchableError:
    discard

var imageChannel: Channel[ImageResult]
imageChannel.open()

var imageThread: Thread[ImageArgs]
var imageStarted, imageInFlight: bool

proc imageProc(args: ImageArgs) {.thread.} =
  var outcome = ImageResult(url: args.url)
  let path = imageCachePath(args.url)
  if fileExists(path):
    outcome.path = path
  else:
    var session: HINTERNET = nil
    try:
      session = openSession()
      let response = httpGet(session, args.url, ImageTimeoutMs)
      if response.statusCode == 200 and response.body.len <= MaxImageBytes and looksLikeImage(response.body):
        createDir(imageCacheDir())
        writeFileAtomic(path, response.body)
        outcome.path = path
    except CatchableError:
      discard
    finally:
      if session != nil: closeSession(session)
  imageChannel.send(outcome)
  if args.notifyHwnd != 0:
    discard PostMessageW(args.notifyHwnd, args.notifyMsg, 0, 0)

proc imageBusy*(): bool = imageInFlight

proc requestImage*(url: string, hwnd: HWND, msg: UINT): bool =
  ## False (nothing started) while the previous download is still running.
  if imageInFlight: return false
  if imageStarted: joinThread(imageThread)
  imageInFlight = true; imageStarted = true
  createThread(imageThread, imageProc, ImageArgs(url: url, notifyHwnd: hwnd, notifyMsg: msg))
  true

proc pollImage*(): tuple[ready: bool, outcome: ImageResult] =
  let received = imageChannel.tryRecv()
  if received.dataAvailable:
    imageInFlight = false
    (true, received.msg)
  else:
    (false, ImageResult())
