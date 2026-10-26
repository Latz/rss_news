## Small helpers: UTF-8 -> UTF-16, time formatting, hashing.
import std/times

proc toUtf16*(text: string, buf: var openArray[uint16]): int =
  ## Converts into `buf` (NUL terminated, truncated if needed). Returns length in code units.
  var i = 0
  var n = 0
  let cap = buf.len - 1
  while i < text.len and n < cap:
    let character = text[i].uint32
    var codepoint: uint32
    if character < 0x80:
      codepoint = character; i += 1
    elif character < 0xE0 and i + 1 < text.len:
      codepoint = ((character and 0x1F) shl 6) or (text[i+1].uint32 and 0x3F); i += 2
    elif character < 0xF0 and i + 2 < text.len:
      codepoint = ((character and 0x0F) shl 12) or ((text[i+1].uint32 and 0x3F) shl 6) or (text[i+2].uint32 and 0x3F); i += 3
    elif i + 3 < text.len:
      codepoint = ((character and 0x07) shl 18) or ((text[i+1].uint32 and 0x3F) shl 12) or
           ((text[i+2].uint32 and 0x3F) shl 6) or (text[i+3].uint32 and 0x3F); i += 4
    else:
      codepoint = 0xFFFD; i += 1
    if codepoint >= 0x10000:
      if n + 1 >= cap: break
      let offset = codepoint - 0x10000
      buf[n] = uint16(0xD800 + (offset shr 10)); inc n
      buf[n] = uint16(0xDC00 + (offset and 0x3FF)); inc n
    else:
      buf[n] = uint16(codepoint); inc n
  buf[n] = 0
  result = n

proc wz*(text: string): seq[uint16] =
  ## NUL-terminated UTF-16 copy (use `addr result[0]`).
  result = newSeq[uint16](text.len * 2 + 2)
  let n = toUtf16(text, result)
  result.setLen(n + 1)

proc nowUnix*(): int64 = getTime().toUnix()

proc fnv1a*(text: string): uint64 =
  result = 14695981039346656037'u64
  for character in text:
    result = (result xor character.uint64) * 1099511628211'u64

proc fmtLocal*(timestamp: int64, format: string): string =
  fromUnix(timestamp).local().format(format)

proc ago*(now, timestamp: int64): string =
  let age = max(0'i64, now - timestamp)
  if age < 90: "jetzt"
  elif age < 3600: $(age div 60) & " Min."
  elif age < 86400: $(age div 3600) & " Std."
  else: $(age div 86400) & " Tg."

proc escField*(text: string): string =
  result = newStringOfCap(text.len)
  for character in text:
    case character
    of '\\': result.add "\\\\"
    of '\t': result.add "\\t"
    of '\n': result.add "\\n"
    of '\r': discard
    else: result.add character

proc unescField*(text: string): string =
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    if text[i] == '\\' and i + 1 < text.len:
      inc i
      case text[i]
      of 't': result.add '\t'
      of 'n': result.add '\n'
      else: result.add text[i]
    else:
      result.add text[i]
    inc i
