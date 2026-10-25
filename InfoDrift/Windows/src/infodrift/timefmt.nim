## Small date parsing/formatting helpers. They replace std/times' format/parse/local/utc, which pull
## the whole calendar and time-zone machinery into the exe; only Time/Duration/getTime stay in use.

import std/[times, strutils]
import winim/lean

const MonthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

proc daysFromCivil(year, month, day: int): int64 =
  ## Days since 1970-01-01 of a proleptic Gregorian date.
  let y = int64(if month <= 2: year - 1 else: year)
  let era = (if y >= 0: y else: y - 399) div 400
  let yoe = y - era * 400
  let mp = int64((month + 9) mod 12)
  let doy = (153 * mp + 2) div 5 + day - 1
  let doe = yoe * 365 + yoe div 4 - yoe div 100 + doy
  era * 146097 + doe - 719468

proc civilFromDays(days: int64): tuple[year, month, day: int] =
  let z = days + 719468
  let era = (if z >= 0: z else: z - 146096) div 146097
  let doe = z - era * 146097
  let yoe = (doe - doe div 1460 + doe div 36524 - doe div 146096) div 365
  let doy = doe - (365 * yoe + yoe div 4 - yoe div 100)
  let mp = (5 * doy + 2) div 153
  let day = int(doy - (153 * mp + 2) div 5 + 1)
  let month = int(if mp < 10: mp + 3 else: mp - 9)
  (int(yoe + era * 400) + (if month <= 2: 1 else: 0), month, day)

proc pad2(n: int): string =
  if n < 10: "0" & $n else: $n

proc stamp(secs: int64, withDate: bool, sep: string, suffix: string): string =
  let (year, month, day) = civilFromDays(secs div 86400 - (if secs mod 86400 < 0: 1 else: 0))
  let rest = int(((secs mod 86400) + 86400) mod 86400)
  let clock = pad2(rest div 3600) & ":" & pad2(rest mod 3600 div 60)
  if withDate:
    $year & "-" & pad2(month) & "-" & pad2(day) & sep & clock & ":" & pad2(rest mod 60) & suffix
  else:
    clock

proc formatUtcIso*(t: Time): string =
  ## "2006-01-02T15:04:05Z"
  stamp(t.toUnix, true, "T", "Z")

proc toLocalSecs(t: Time): int64 =
  ## Unix-style seconds shifted by the local zone offset valid at that instant.
  let secs = t.toUnix
  if secs < 0: return secs
  let (year, month, day) = civilFromDays(secs div 86400)
  let rest = int(secs mod 86400)
  var utc = SYSTEMTIME(wYear: WORD(year), wMonth: WORD(month), wDay: WORD(day),
                       wHour: WORD(rest div 3600), wMinute: WORD(rest mod 3600 div 60), wSecond: WORD(rest mod 60))
  var loc: SYSTEMTIME
  if SystemTimeToTzSpecificLocalTime(nil, addr utc, addr loc) == 0: return secs
  daysFromCivil(int(loc.wYear), int(loc.wMonth), int(loc.wDay)) * 86400 +
    int64(loc.wHour) * 3600 + int64(loc.wMinute) * 60 + int64(loc.wSecond)

proc formatLocalClock*(t: Time): string =
  ## "HH:mm" in the local zone.
  stamp(toLocalSecs(t), false, "", "")

proc formatLocalDateTime*(t: Time): string =
  ## "yyyy-MM-dd HH:mm:ss" in the local zone.
  stamp(toLocalSecs(t), true, " ", "")

# ---- parsing ----

type Cursor = object
  s: string
  i: int

proc number(c: var Cursor, minDigits, maxDigits: int, value: var int): bool =
  var n = 0
  var digits = 0
  while digits < maxDigits and c.i < c.s.len and c.s[c.i] in {'0'..'9'}:
    n = n * 10 + ord(c.s[c.i]) - ord('0')
    inc c.i
    inc digits
  value = n
  digits >= minDigits

proc skipSpaces(c: var Cursor) =
  while c.i < c.s.len and c.s[c.i] == ' ': inc c.i

proc eat(c: var Cursor, ch: char): bool =
  if c.i < c.s.len and c.s[c.i] == ch:
    inc c.i
    true
  else:
    false

proc zoneOffset(c: var Cursor, offsetSecs: var int): bool =
  ## "", "Z", "GMT", "UTC", "UT", "+hh", "+hhmm", "+hh:mm". Anything else (EST, ...) is rejected.
  offsetSecs = 0
  c.skipSpaces()
  if c.i >= c.s.len: return true
  if c.s[c.i] in {'+', '-'}:
    let sign = if c.s[c.i] == '-': -1 else: 1
    inc c.i
    var hh, mm: int
    if not c.number(2, 2, hh): return false
    discard c.eat(':')
    if c.i < c.s.len and not c.number(2, 2, mm): return false
    offsetSecs = sign * (hh * 3600 + mm * 60)
    return c.i == c.s.len
  let zone = c.s[c.i .. ^1]
  zone in ["Z", "z", "GMT", "UTC", "UT"]

proc finish(c: var Cursor, year, month, day, hh, mm, ss: int, outTime: var Time): bool =
  if month < 1 or month > 12 or day < 1 or day > 31 or hh > 23 or mm > 59 or ss > 60: return false
  var offset: int
  if not c.zoneOffset(offset): return false
  outTime = fromUnix(daysFromCivil(year, month, day) * 86400 + hh * 3600 + mm * 60 + ss - offset)
  true

proc parseIso(c: var Cursor, outTime: var Time): bool =
  var year, month, day, hh, mm, ss: int
  if not (c.number(4, 4, year) and c.eat('-') and c.number(2, 2, month) and c.eat('-') and c.number(2, 2, day)): return false
  if not (c.eat('T') or c.eat(' ')): return false
  if not (c.number(2, 2, hh) and c.eat(':') and c.number(2, 2, mm) and c.eat(':') and c.number(2, 2, ss)): return false
  if c.eat('.'):   # fractional seconds are ignored
    while c.i < c.s.len and c.s[c.i] in {'0'..'9'}: inc c.i
  c.finish(year, month, day, hh, mm, ss, outTime)

proc parseRfc822(c: var Cursor, outTime: var Time): bool =
  var day, year, hh, mm, ss: int
  if c.i + 3 < c.s.len and c.s[c.i + 3] == ',':   # optional "Mon, "
    c.i += 4
    c.skipSpaces()
  if not c.number(1, 2, day): return false
  c.skipSpaces()
  if c.i + 3 > c.s.len: return false
  let name = c.s[c.i ..< c.i + 3].toLowerAscii()
  var month = 0
  for idx, m in MonthNames:
    if m == name: month = idx + 1
  if month == 0: return false
  c.i += 3
  c.skipSpaces()
  if not c.number(4, 4, year): return false
  c.skipSpaces()
  if not (c.number(2, 2, hh) and c.eat(':') and c.number(2, 2, mm) and c.eat(':') and c.number(2, 2, ss)): return false
  c.finish(year, month, day, hh, mm, ss, outTime)

proc parseDate*(s: string, outTime: var Time): bool =
  ## Reads an RSS (RFC 822/1123) or Atom (ISO 8601) date; a missing zone counts as UTC.
  ## False (result untouched) when it matches neither.
  let text = s.strip()
  if text.len == 0: return false
  var c = Cursor(s: text)
  if text.len > 3 and text[0] in {'0'..'9'} and text.len > 4 and text[4] == '-':
    parseIso(c, outTime)
  else:
    parseRfc822(c, outTime)
