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
    read*, star*, later*: bool
    aiDone*, timeless*: bool
    score*: uint16       ## AI importance in hundredths (100..1000 = 1.00..10.00), 0 = not rated (ai.nim)
    aiTries*: uint8      ## failed rating attempts
    ctype*: uint8        ## ai.ContentType ordinal
    lead*: uint64        ## id of the story this one was folded into by the AI (0 = own lead)
    title*, link*, summary*: string
    cat*, aiSum*, hero*: string  ## AI category, one-line summary, neutral headline
    clustered*: bool     ## already compared by the AI merge step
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

proc fnv64*(text: string): uint64 =
  result = 14695981039346656037'u64
  for character in text:
    result = (result xor character.uint64) * 1099511628211'u64

proc fit*(text: string, cols: int): string =
  ## Truncate to `cols` runes, appending an ellipsis when cut.
  if cols <= 0: return ""
  if text.len <= cols: return text       # bytes <= cols implies runes <= cols
  let n = text.runeLen
  if n <= cols: return text
  if cols == 1: return "…"
  result = text[0 ..< text.runeOffset(cols - 1)] & "…"

proc wrap*(text: string, cols: int): seq[string] =
  var line = ""
  var lineLength = 0
  for w in text.splitWhitespace:
    var word = w
    var wordLength = word.runeLen
    if wordLength > cols:
      if lineLength > 0:
        result.add line
        line = ""
        lineLength = 0
      while word.runeLen > cols:
        let offset = word.runeOffset(cols)
        result.add word[0 ..< offset]
        word = word[offset .. ^1]
      line = word
      lineLength = word.runeLen
      continue
    if lineLength == 0:
      line = word
      lineLength = wordLength
    elif lineLength + 1 + wordLength <= cols:
      line.add ' '
      line.add word
      lineLength += 1 + wordLength
    else:
      result.add line
      line = word
      lineLength = wordLength
  if lineLength > 0: result.add line

proc toW*(text: string): seq[uint16] =
  ## UTF-8 -> NUL-terminated UTF-16.
  for rune in text.runes:
    let codepoint = rune.int32
    if codepoint >= 0x10000:
      let surrogateOffset = codepoint - 0x10000
      result.add uint16(0xD800 + (surrogateOffset shr 10))
      result.add uint16(0xDC00 + (surrogateOffset and 0x3FF))
    else:
      result.add uint16(codepoint)
  result.add 0'u16
