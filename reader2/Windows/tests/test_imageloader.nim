import std/[os, times, monotimes, strutils]
import unittest2
import winim/lean
import imageloader

proc bmp(w, h: int): string =
  ## A 24-bit BMP of w x h grey pixels (w * 3 divisible by 4: no row padding).
  let pixelBytes = w * h * 3
  result = "BM"
  proc u32(v: int): string = (for i in 0 .. 3: result.add char((v shr (8 * i)) and 0xFF))
  proc u16(v: int): string = (for i in 0 .. 1: result.add char((v shr (8 * i)) and 0xFF))
  result.add u32(54 + pixelBytes) & u32(0) & u32(54)
  result.add u32(40) & u32(w) & u32(h) & u16(1) & u16(24) & u32(0) & u32(pixelBytes) & u32(2835) & u32(2835) & u32(0) & u32(0)
  for _ in 0 ..< pixelBytes: result.add '\x80'

proc cachePath(dir, url: string): string =
  var hash = 14695981039346656037'u64
  for c in url: hash = (hash xor uint64(c.uint8)) * 1099511628211'u64
  dir / (toHex(hash) & ".img")

suite "imageloader":
  let dir = getTempDir() / ("reader2_images_" & $getCurrentProcessId())
  createDir(dir)
  defer: removeDir(dir)
  setImageCache(dir)

  test "a cached picture is decoded on the loader thread in the sizes asked for, without the network":
    let url = "https://does-not-exist.invalid/picture.bmp"   # a download would fail: the bytes must come from the cache
    writeFile(cachePath(dir, url), bmp(400, 240))
    queueImage(HWND(0), url, 0, thumb = true)
    var got: seq[Loaded]
    let start = getMonoTime()
    while got.len == 0 and (getMonoTime() - start).inSeconds < 10:
      got = pollImages(10).loaded
      sleep(20)
    check got.len == 1
    check not got[0].failed
    check got[0].thumb.width == ThumbWidth and got[0].thumb.height == 192 and got[0].thumb.data.len == ThumbWidth * 192 * 4
    check got[0].full.data.len == 0   # not asked for

  test "an unreachable picture that is not cached fails":
    queueImage(HWND(0), "https://does-not-exist.invalid/missing.bmp", 0)
    var got: seq[Loaded]
    let start = getMonoTime()
    while got.len == 0 and (getMonoTime() - start).inSeconds < 30:
      got = pollImages(10).loaded
      sleep(50)
    check got.len == 1 and got[0].failed

  test "the clean-up deletes the least recently used files beyond the limit":
    for name in ["a", "b", "c"]:
      writeFile(dir / (name & ".img"), newString(1000))
    setLastModificationTime(dir / "a.img", getTime() - initDuration(hours = 3))
    setLastModificationTime(dir / "b.img", getTime() - initDuration(hours = 2))
    setLastModificationTime(dir / "c.img", getTime() - initDuration(hours = 1))
    pruneCache(limit = 2500 + int(getFileSize(cachePath(dir, "https://does-not-exist.invalid/picture.bmp"))))
    check fileExists(dir / "c.img") and fileExists(dir / "b.img") and not fileExists(dir / "a.img")
