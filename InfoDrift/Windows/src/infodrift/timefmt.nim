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
  let shiftedMonth = int64((month + 9) mod 12)
  let doy = (153 * shiftedMonth + 2) div 5 + day - 1
  let doe = yoe * 365 + yoe div 4 - yoe div 100 + doy
  era * 146097 + doe - 719468

proc civilFromDays(days: int64): tuple[year, month, day: int] =
  let shiftedDays = days + 719468
  let era = (if shiftedDays >= 0: shiftedDays else: shiftedDays - 146096) div 146097
  let doe = shiftedDays - era * 146097
  let yoe = (doe - doe div 1460 + doe div 36524 - doe div 146096) div 365
  let doy = doe - (365 * yoe + yoe div 4 - yoe div 100)
  let shiftedMonth = (5 * doy + 2) div 153
  let day = int(doy - (153 * shiftedMonth + 2) div 5 + 1)
  let month = int(if shiftedMonth < 10: shiftedMonth + 3 else: shiftedMonth - 9)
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

proc formatUtcIso*(time: Time): string =
  ## "2006-01-02T15:04:05Z"
  stamp(time.toUnix, true, "T", "Z")

proc toLocalSecs(time: Time): int64 =
  ## Unix-style seconds shifted by the local zone offset valid at that instant.
  let secs = time.toUnix
  if secs < 0: return secs
  let (year, month, day) = civilFromDays(secs div 86400)
  let rest = int(secs mod 86400)
  var utc = SYSTEMTIME(wYear: WORD(year), wMonth: WORD(month), wDay: WORD(day),
                       wHour: WORD(rest div 3600), wMinute: WORD(rest mod 3600 div 60), wSecond: WORD(rest mod 60))
  var loc: SYSTEMTIME
  if SystemTimeToTzSpecificLocalTime(nil, addr utc, addr loc) == 0: return secs
  daysFromCivil(int(loc.wYear), int(loc.wMonth), int(loc.wDay)) * 86400 +
    int64(loc.wHour) * 3600 + int64(loc.wMinute) * 60 + int64(loc.wSecond)

proc formatLocalClock*(time: Time): string =
  ## "HH:mm" in the local zone.
  stamp(toLocalSecs(time), false, "", "")

proc formatLocalDateTime*(time: Time): string =
  ## "yyyy-MM-dd HH:mm:ss" in the local zone.
  stamp(toLocalSecs(time), true, " ", "")

# ---- parsing ----

type Cursor = object
  s: string
  i: int

proc number(cursor: var Cursor, minDigits, maxDigits: int, value: var int): bool =
  var n = 0
  var digits = 0
  while digits < maxDigits and cursor.i < cursor.s.len and cursor.s[cursor.i] in {'0'..'9'}:
    n = n * 10 + ord(cursor.s[cursor.i]) - ord('0')
    inc cursor.i
    inc digits
  value = n
  digits >= minDigits

proc skipSpaces(cursor: var Cursor) =
  while cursor.i < cursor.s.len and cursor.s[cursor.i] == ' ': inc cursor.i

proc eat(cursor: var Cursor, ch: char): bool =
  if cursor.i < cursor.s.len and cursor.s[cursor.i] == ch:
    inc cursor.i
    true
  else:
    false

proc zoneOffset(cursor: var Cursor, offsetSecs: var int): bool =
  ## "", "Z", "GMT", "UTC", "UT", "+hh", "+hhmm", "+hh:mm". Anything else (EST, ...) is rejected.
  offsetSecs = 0
  cursor.skipSpaces()
  if cursor.i >= cursor.s.len: return true
  if cursor.s[cursor.i] in {'+', '-'}:
    let sign = if cursor.s[cursor.i] == '-': -1 else: 1
    inc cursor.i
    var hour, minute: int
    if not cursor.number(2, 2, hour): return false
    discard cursor.eat(':')
    if cursor.i < cursor.s.len and not cursor.number(2, 2, minute): return false
    offsetSecs = sign * (hour * 3600 + minute * 60)
    return cursor.i == cursor.s.len
  let zone = cursor.s[cursor.i .. ^1]
  zone in ["Z", "z", "GMT", "UTC", "UT"]

proc finish(cursor: var Cursor, year, month, day, hour, minute, second: int, outTime: var Time): bool =
  if month < 1 or month > 12 or day < 1 or day > 31 or hour > 23 or minute > 59 or second > 60: return false
  var offset: int
  if not cursor.zoneOffset(offset): return false
  outTime = fromUnix(daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second - offset)
  true

proc parseIso(cursor: var Cursor, outTime: var Time): bool =
  var year, month, day, hour, minute, second: int
  if not (cursor.number(4, 4, year) and cursor.eat('-') and cursor.number(2, 2, month) and cursor.eat('-') and cursor.number(2, 2, day)): return false
  if not (cursor.eat('T') or cursor.eat(' ')): return false
  if not (cursor.number(2, 2, hour) and cursor.eat(':') and cursor.number(2, 2, minute) and cursor.eat(':') and cursor.number(2, 2, second)): return false
  if cursor.eat('.'):   # fractional seconds are ignored
    while cursor.i < cursor.s.len and cursor.s[cursor.i] in {'0'..'9'}: inc cursor.i
  cursor.finish(year, month, day, hour, minute, second, outTime)

proc parseRfc822(cursor: var Cursor, outTime: var Time): bool =
  var day, year, hour, minute, second: int
  if cursor.i + 3 < cursor.s.len and cursor.s[cursor.i + 3] == ',':   # optional "Mon, "
    cursor.i += 4
    cursor.skipSpaces()
  if not cursor.number(1, 2, day): return false
  cursor.skipSpaces()
  if cursor.i + 3 > cursor.s.len: return false
  let name = cursor.s[cursor.i ..< cursor.i + 3].toLowerAscii()
  var month = 0
  for idx, monthName in MonthNames:
    if monthName == name: month = idx + 1
  if month == 0: return false
  cursor.i += 3
  cursor.skipSpaces()
  if not cursor.number(4, 4, year): return false
  cursor.skipSpaces()
  if not (cursor.number(2, 2, hour) and cursor.eat(':') and cursor.number(2, 2, minute) and cursor.eat(':') and cursor.number(2, 2, second)): return false
  cursor.finish(year, month, day, hour, minute, second, outTime)

proc parseDate*(dateText: string, outTime: var Time): bool =
  ## Reads an RSS (RFC 822/1123) or Atom (ISO 8601) date; a missing zone counts as UTC.
  ## False (result untouched) when it matches neither.
  let text = dateText.strip()
  if text.len == 0: return false
  var cursor = Cursor(s: text)
  if text.len > 3 and text[0] in {'0'..'9'} and text.len > 4 and text[4] == '-':
    parseIso(cursor, outTime)
  else:
    parseRfc822(cursor, outTime)
