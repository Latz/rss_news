## Shared data types and tiny helpers.
import std/strutils
from std/unicode import runes, runeLen, runeOffset

type
  Story* = object
    id*: uint64
    feed*: int32
    t*: int64            ## unix publish time
    cover*: uint8        ## number of distinct sources covering the same topic
    sig*: array[4, uint64]  ## 256-bit token signature (recent stories only), prefilter for related()
    read*, star*: bool
    aiDone*, timeless*: bool
    score*: uint16       ## AI importance in hundredths (100..1000 = 1.00..10.00), 0 = not rated (ai.nim)
    aiTries*: uint8      ## failed rating attempts
    ctype*: uint8        ## ai.ContentType ordinal
    lead*: uint64        ## id of the story this one was folded into by the AI (0 = own lead)
    title*, link*, summary*: string
    cat*, aiSum*, hero*: string  ## AI category, one-line summary, neutral headline
    kw*: string          ## AI keywords: comma-separated English names of the story, a language-neutral key for coverage / clustering

  FeedStatus* = enum fsNew, fsLoading, fsOk, fsErr

  Feed* = object
    name*, url*, cat*: string
    status*: FeedStatus
    err*: string
    lastFetch*, nextFetch*: int64
    etag*, lastMod*: string
    unread*, total*: int
    spark*: array[24, uint16]   ## stories per hour, oldest first
    color*: uint32
    ms*: int

proc fnv64*(s: string): uint64 =
  result = 14695981039346656037'u64
  for c in s:
    result = (result xor c.uint64) * 1099511628211'u64

proc fit*(s: string, cols: int): string =
  ## Truncate to `cols` runes, appending an ellipsis when cut.
  if cols <= 0: return ""
  if s.len <= cols: return s       # bytes <= cols implies runes <= cols
  let n = s.runeLen
  if n <= cols: return s
  if cols == 1: return "…"
  result = s[0 ..< s.runeOffset(cols - 1)] & "…"

proc wrap*(s: string, cols: int): seq[string] =
  var line = ""
  var ll = 0
  for w in s.splitWhitespace:
    var word = w
    var wl = word.runeLen
    if wl > cols:
      if ll > 0:
        result.add line
        line = ""
        ll = 0
      while word.runeLen > cols:
        let o = word.runeOffset(cols)
        result.add word[0 ..< o]
        word = word[o .. ^1]
      line = word
      ll = word.runeLen
      continue
    if ll == 0:
      line = word
      ll = wl
    elif ll + 1 + wl <= cols:
      line.add ' '
      line.add word
      ll += 1 + wl
    else:
      result.add line
      line = word
      ll = wl
  if ll > 0: result.add line

proc toW*(s: string): seq[uint16] =
  ## UTF-8 -> NUL-terminated UTF-16.
  for r in s.runes:
    let c = r.int32
    if c >= 0x10000:
      let v = c - 0x10000
      result.add uint16(0xD800 + (v shr 10))
      result.add uint16(0xDC00 + (v and 0x3FF))
    else:
      result.add uint16(c)
  result.add 0'u16
