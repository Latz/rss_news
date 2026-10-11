## Small helpers: UTF-8 -> UTF-16, time formatting, hashing.
import std/times

proc toUtf16*(s: string, buf: var openArray[uint16]): int =
  ## Converts into `buf` (NUL terminated, truncated if needed). Returns length in code units.
  var i = 0
  var n = 0
  let cap = buf.len - 1
  while i < s.len and n < cap:
    let c = s[i].uint32
    var cp: uint32
    if c < 0x80:
      cp = c; i += 1
    elif c < 0xE0 and i + 1 < s.len:
      cp = ((c and 0x1F) shl 6) or (s[i+1].uint32 and 0x3F); i += 2
    elif c < 0xF0 and i + 2 < s.len:
      cp = ((c and 0x0F) shl 12) or ((s[i+1].uint32 and 0x3F) shl 6) or (s[i+2].uint32 and 0x3F); i += 3
    elif i + 3 < s.len:
      cp = ((c and 0x07) shl 18) or ((s[i+1].uint32 and 0x3F) shl 12) or
           ((s[i+2].uint32 and 0x3F) shl 6) or (s[i+3].uint32 and 0x3F); i += 4
    else:
      cp = 0xFFFD; i += 1
    if cp >= 0x10000:
      if n + 1 >= cap: break
      let v = cp - 0x10000
      buf[n] = uint16(0xD800 + (v shr 10)); inc n
      buf[n] = uint16(0xDC00 + (v and 0x3FF)); inc n
    else:
      buf[n] = uint16(cp); inc n
  buf[n] = 0
  result = n

proc wz*(s: string): seq[uint16] =
  ## NUL-terminated UTF-16 copy (use `addr result[0]`).
  result = newSeq[uint16](s.len * 2 + 2)
  let n = toUtf16(s, result)
  result.setLen(n + 1)

proc nowUnix*(): int64 = getTime().toUnix()

proc fnv1a*(s: string): uint64 =
  result = 14695981039346656037'u64
  for c in s:
    result = (result xor c.uint64) * 1099511628211'u64

proc fmtLocal*(t: int64, f: string): string =
  fromUnix(t).local().format(f)

proc ago*(now, t: int64): string =
  let d = max(0'i64, now - t)
  if d < 90: "jetzt"
  elif d < 3600: $(d div 60) & " Min."
  elif d < 86400: $(d div 3600) & " Std."
  else: $(d div 86400) & " Tg."

proc escField*(s: string): string =
  result = newStringOfCap(s.len)
  for c in s:
    case c
    of '\\': result.add "\\\\"
    of '\t': result.add "\\t"
    of '\n': result.add "\\n"
    of '\r': discard
    else: result.add c

proc unescField*(s: string): string =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '\\' and i + 1 < s.len:
      inc i
      case s[i]
      of 't': result.add '\t'
      of 'n': result.add '\n'
      else: result.add s[i]
    else:
      result.add s[i]
    inc i
