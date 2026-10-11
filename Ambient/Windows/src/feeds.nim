## RSS 2.0 / Atom fetching (WinHTTP) and parsing. No third-party dependencies.
import std/[strutils, sets, algorithm]
from std/unicode import Rune, toUTF8
import winim/lean
import winim/inc/winhttp
import types, wstr

# ---------------------------------------------------------------- text utils

proc decodeEntities*(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i + 1)
      if semi > i and semi - i <= 10:
        let ent = s[i + 1 ..< semi]
        var done = true
        case ent
        of "amp": result.add '&'
        of "lt": result.add '<'
        of "gt": result.add '>'
        of "quot": result.add '"'
        of "apos": result.add '\''
        of "nbsp": result.add ' '
        of "hellip": result.add "…"
        of "ndash": result.add "–"
        of "mdash": result.add "—"
        else:
          if ent.len > 1 and ent[0] == '#':
            try:
              let code = if ent[1] in {'x', 'X'}: parseHexInt(ent[2 .. ^1])
                         else: parseInt(ent[1 .. ^1])
              result.add Rune(code).toUTF8
            except ValueError:
              done = false
          else:
            done = false
        if done:
          i = semi + 1
          continue
    result.add s[i]
    inc i

proc stripTags*(s: string): string =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '<' and i + 1 < s.len and (s[i + 1].isAlphaAscii or s[i + 1] in {'/', '!'}):
      let e = s.find('>', i)
      if e < 0: break
      i = e + 1
      result.add ' '
    else:
      result.add s[i]
      inc i

proc collapseWs*(s: string): string =
  var prevSpace = true
  for c in s:
    if c in {' ', '\t', '\r', '\n', '\xA0'}:
      if not prevSpace: result.add ' '
      prevSpace = true
    else:
      result.add c
      prevSpace = false
  result.strip

proc unwrapCdata(s: string): string =
  let t = s.strip
  if t.startsWith("<![CDATA[") and t.endsWith("]]>"):
    t[9 ..< t.len - 3]
  else: s

proc cleanText*(raw: string): string =
  collapseWs(decodeEntities(stripTags(decodeEntities(unwrapCdata(raw)))))

proc summarize*(raw: string, title = "", maxChars = 170): string =
  ## Local extractive teaser: first two sentences of the cleaned description.
  var t = cleanText(raw)
  if t.startsWith(title) and title.len > 0: t = t[title.len .. ^1].strip(chars = {' ', ':', '-'})
  if t.len == 0: return ""
  var sentences = 0
  var cut = t.len
  var i = 0
  while i < t.len:
    if t[i] in {'.', '!', '?'} and (i + 1 >= t.len or t[i + 1] == ' ') and i > 12:
      inc sentences
      if sentences == 2:
        cut = i + 1
        break
    inc i
  result = t[0 ..< cut]
  if result.len > maxChars:
    var e = maxChars
    while e > maxChars div 2 and result[e] != ' ': dec e
    result = result[0 ..< e].strip(chars = {' ', ',', ';', ':'}) & "…"

# ---------------------------------------------------------------- dates

proc daysFromCivil(y0, m, d: int): int64 =
  let y = if m <= 2: y0 - 1 else: y0
  let era = (if y >= 0: y else: y - 399) div 400
  let yoe = y - era * 400
  let mp = (m + 9) mod 12
  let doy = (153 * mp + 2) div 5 + d - 1
  let doe = yoe * 365 + yoe div 4 - yoe div 100 + doy
  int64(era) * 146097 + doe - 719468

const Months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

proc tzOffset(tz: string): int64 =
  if tz.len >= 5 and tz[0] in {'+', '-'}:
    try:
      let hh = parseInt(tz[1 .. 2])
      let mm = parseInt(tz[^2 .. ^1])
      let secs = int64(hh * 3600 + mm * 60)
      return if tz[0] == '-': -secs else: secs
    except ValueError: discard
  0

proc parseDate*(s0: string): int64 =
  ## RFC-822 (RSS) or ISO-8601 (Atom) -> unix seconds, 0 on failure.
  let s = s0.strip
  try:
    if s.len >= 10 and s[4] == '-' and s[7] == '-':
      let y = parseInt(s[0 .. 3]); let mo = parseInt(s[5 .. 6]); let d = parseInt(s[8 .. 9])
      var secs = daysFromCivil(y, mo, d) * 86400
      if s.len >= 19 and s[10] in {'T', ' '}:
        secs += parseInt(s[11 .. 12]) * 3600 + parseInt(s[14 .. 15]) * 60 + parseInt(s[17 .. 18])
        var j = 19
        if j < s.len and s[j] == '.':
          inc j
          while j < s.len and s[j].isDigit: inc j
        if j < s.len and s[j] in {'+', '-'}:
          let z = s[j .. ^1].replace(":", "")
          secs -= tzOffset(z)
      return secs
    var parts = s.splitWhitespace
    if parts.len > 0 and parts[0].endsWith(","): parts.delete(0)
    if parts.len < 4: return 0
    let d = parseInt(parts[0])
    let mo = Months.find(parts[1].toLowerAscii[0 .. 2]) + 1
    if mo == 0: return 0
    var y = parseInt(parts[2])
    if y < 100: y += (if y < 70: 2000 else: 1900)
    let hms = parts[3].split(':')
    var secs = daysFromCivil(y, mo, d) * 86400 + parseInt(hms[0]) * 3600 + parseInt(hms[1]) * 60
    if hms.len > 2: secs += parseInt(hms[2])
    if parts.len > 4: secs -= tzOffset(parts[4])
    secs
  except CatchableError:
    0

# ---------------------------------------------------------------- XML scanning

proc nameEnd(c: char): bool = c in {'>', ' ', '/', '\t', '\n', '\r'}

proc findOpen(x: string, tag: string, start: int): int =
  var i = start
  let pat = "<" & tag
  while true:
    i = x.find(pat, i)
    if i < 0: return -1
    let n = i + pat.len
    if n < x.len and nameEnd(x[n]): return i
    i = n

proc tagText(x, tag: string): string =
  let o = x.findOpen(tag, 0)
  if o < 0: return ""
  let gt = x.find('>', o)
  if gt < 0 or x[gt - 1] == '/': return ""
  let c = x.find("</" & tag & ">", gt)
  if c < 0: return ""
  x[gt + 1 ..< c]

proc attrOf(tagStr, name: string): string =
  let k = tagStr.find(name & "=\"")
  if k < 0: return ""
  let s = k + name.len + 2
  let e = tagStr.find('"', s)
  if e < 0: "" else: tagStr[s ..< e]

proc atomLink(entry: string): string =
  var i = 0
  while true:
    let o = entry.findOpen("link", i)
    if o < 0: return ""
    let gt = entry.find('>', o)
    if gt < 0: return ""
    let t = entry[o .. gt]
    let rel = attrOf(t, "rel")
    if rel == "" or rel == "alternate": return decodeEntities(attrOf(t, "href"))
    i = gt

proc blocks(x, tag: string): seq[string] =
  var i = 0
  while true:
    let o = x.findOpen(tag, i)
    if o < 0: break
    let c = x.find("</" & tag & ">", o)
    if c < 0: break
    result.add x[o ..< c]
    i = c + tag.len + 3

proc priorityFromTitle*(t: string): PriorityLevel =
  let l = t.toLowerAscii
  if "eilmeldung" in l or "breaking" in l or "+++" in l or l.startsWith("live:"): plBreaking
  else: plNormal

proc latin1ToUtf8(s: string): string =
  for c in s:
    if c.byte < 128: result.add c
    else: result.add Rune(c.byte.int).toUTF8

proc parseFeed*(xmlIn: string, publisher: string, nowT: int64): seq[HeadlineItem] =
  var xml = xmlIn
  if xml.len > 0 and xml[0 ..< min(xml.len, 200)].toLowerAscii.contains("iso-8859-1"):
    xml = latin1ToUtf8(xml)
  var entries = blocks(xml, "item")
  let atom = entries.len == 0
  if atom: entries = blocks(xml, "entry")
  for e in entries:
    let title = cleanText(tagText(e, "title"))
    if title.len == 0: continue
    var link: string
    if atom: link = atomLink(e)
    else:
      link = cleanText(tagText(e, "link"))
      if link.len == 0: link = decodeEntities(attrOf(e[e.findOpen("link", 0) .. ^1], "href"))
    if not (link.startsWith("http://") or link.startsWith("https://")): continue
    var desc = tagText(e, if atom: "summary" else: "description")
    if desc.len == 0: desc = tagText(e, if atom: "content" else: "content:encoded")
    var date = parseDate(tagText(e, if atom: "published" else: "pubDate"))
    if date == 0: date = parseDate(tagText(e, "updated"))
    if date == 0: date = parseDate(tagText(e, "dc:date"))
    if date == 0 or date > nowT + 3600: date = nowT
    result.add HeadlineItem(
      id: link, title: title, summary: summarize(desc, title), url: link,
      publisher: publisher, pubTime: date, priority: priorityFromTitle(title),
      publishers: @[publisher])

# ---------------------------------------------------------------- clustering

proc tokens(t: string): HashSet[string] =
  for w in t.toLowerAscii.split({' ', ',', '.', ':', ';', '-', '"', '\'', '?', '!', '(', ')', '|', '/'}):
    if w.len >= 4: result.incl w

proc jaccard(a, b: HashSet[string]): float =
  if a.len == 0 or b.len == 0: return 0
  let inter = (a * b).len
  inter / (a.len + b.len - inter)

proc mergeClusters*(items: seq[HeadlineItem], nowT: int64): seq[HeadlineItem] =
  ## Drops duplicate URLs and folds near-identical titles from different
  ## publishers into one item (priority -> plHigh, all publishers listed).
  var sorted = items
  sorted.sort(proc(a, b: HeadlineItem): int = cmp(b.pubTime, a.pubTime))
  var toks: seq[HashSet[string]]
  var seen = initHashSet[string]()
  for it in sorted:
    if nowT - it.pubTime > 48 * 3600 or it.id in seen: continue
    seen.incl it.id
    let tk = tokens(it.title)
    var merged = false
    for i in 0 ..< result.len:
      if jaccard(tk, toks[i]) >= 0.5:
        if it.publisher notin result[i].publishers:
          result[i].publishers.add it.publisher
        if result[i].priority < plHigh: result[i].priority = plHigh
        merged = true
        break
    if not merged:
      result.add it
      toks.add tk
    if result.len >= 200: break
  for it in result.mitems:
    if it.priority == plNormal and nowT - it.pubTime > 24 * 3600: it.priority = plLow

# ---------------------------------------------------------------- HTTP

proc fetchUrl*(url: string, maxBytes = 3_000_000): string =
  ## Returns "" on any failure.
  var https = false
  var rest = url
  if url.startsWith("https://"): https = true; rest = url[8 .. ^1]
  elif url.startsWith("http://"): rest = url[7 .. ^1]
  else: return ""
  let slash = rest.find('/')
  var hostPort = if slash < 0: rest else: rest[0 ..< slash]
  let path = if slash < 0: "/" else: rest[slash .. ^1]
  var port = if https: 443 else: 80
  let colon = hostPort.find(':')
  if colon > 0:
    try: port = parseInt(hostPort[colon + 1 .. ^1])
    except ValueError: return ""
    hostPort = hostPort[0 ..< colon]

  var agent = toWz("GlanceNews/1.0")
  var hostW = toWz(hostPort)
  var pathW = toWz(path)
  var verb = toWz("GET")
  var hdrs = toWz("Accept: application/rss+xml, application/atom+xml, application/xml, text/xml, */*\r\n")

  let ses = WinHttpOpen(wp(agent), 4, nil, nil, 0)  # automatic proxy
  if ses == nil: return ""
  defer: discard WinHttpCloseHandle(ses)
  discard WinHttpSetTimeouts(ses, 8000, 8000, 10000, 15000)
  let con = WinHttpConnect(ses, wp(hostW), port.INTERNET_PORT, 0)
  if con == nil: return ""
  defer: discard WinHttpCloseHandle(con)
  let req = WinHttpOpenRequest(con, wp(verb), wp(pathW), nil, nil, nil,
                               if https: WINHTTP_FLAG_SECURE else: 0)
  if req == nil: return ""
  defer: discard WinHttpCloseHandle(req)
  var decomp: DWORD = 3  # WINHTTP_DECOMPRESSION_FLAG_ALL
  discard WinHttpSetOption(req, 118, addr decomp, 4)
  if WinHttpSendRequest(req, wp(hdrs), DWORD(-1), nil, 0, 0, 0) == 0: return ""
  if WinHttpReceiveResponse(req, nil) == 0: return ""
  var status: DWORD
  var sz: DWORD = 4
  if WinHttpQueryHeaders(req, 19 or 0x20000000, nil, addr status, addr sz, nil) == 0 or
     status != 200: return ""
  var buf: array[16384, byte]
  while result.len < maxBytes:
    var got: DWORD
    if WinHttpReadData(req, addr buf[0], 16384, addr got) == 0 or got == 0: break
    let old = result.len
    result.setLen(old + got.int)
    copyMem(addr result[old], addr buf[0], got.int)

proc loadAll*(feeds: seq[FeedSource], nowT: int64): seq[HeadlineItem] =
  var all: seq[HeadlineItem]
  for f in feeds:
    let body = fetchUrl(f.url)
    if body.len > 0: all.add parseFeed(body, f.name, nowT)
  mergeClusters(all, nowT)
