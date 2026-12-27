## The decoded picture of glassui's imguilite.Pixels, decoded by Qt (QImage reads JPEG, PNG, GIF, WebP, ... through
## its image plugins). Thread-safe: QImage needs no QApplication for loading and scaling.
##
## Input:  the bytes of an image file and the largest width wanted.
## Output: the pixels with their size and hash; empty data when the bytes are no readable image.
from std/hashes import hash
import std/os

const glue = currentSourcePath().parentDir.parentDir / "feedmatrix" / "qtglue.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

type Pixels* = object
  ## A decoded picture: `width` x `height` premultiplied BGRA bytes in `data` ("" = the bytes were no readable image).
  width*, height*: int
  hash*: uint64            ## average hash (8 x 8 grey): copies of one picture in other sizes differ in a few bits
  data*: string

proc glueDecode(bytes: pointer, len, maxWidth: cint, w, h: ptr cint, hash: ptr culonglong): ptr UncheckedArray[byte] {.
  importcpp: "rg::decodeImage(@)", header: glue.}
  ## Decodes an image file.
  ## Input:  bytes, len: the file's bytes; maxWidth: largest width wanted
  ## Output: premultiplied BGRA, freed with glueFreePixels, nil = no readable image; w, h, hash: size and average hash
proc glueFreePixels(pixels: ptr UncheckedArray[byte]) {.importcpp: "rg::freePixels(@)", header: glue.}
  ## Frees what glueDecode returned.
  ## Input:  pixels: the pixels
  ## Output: none

proc decodeImage*(bytes: string, maxWidth: int): Pixels {.gcsafe.} =
  ## Decodes an image file's bytes, scaled down to at most `maxWidth`. Any thread.
  ## Input:  bytes: the file's bytes; maxWidth: as above
  ## Output: the picture, `data` = "" when it cannot be read
  if bytes.len == 0: return
  var w, h: cint
  var hash: culonglong
  let pixels = glueDecode(unsafeAddr bytes[0], cint(bytes.len), cint(maxWidth), addr w, addr h, addr hash)
  if pixels == nil: return
  result = Pixels(width: int(w), height: int(h), hash: uint64(hash), data: newString(int(w) * int(h) * 4))
  copyMem(addr result.data[0], pixels, result.data.len)
  glueFreePixels(pixels)
