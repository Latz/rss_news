## HTML -> Markdown for article bodies, plus the small helpers around it (type guess, teaser).
import std/[strutils, unicode]
import ../model/types

proc decodeEntities*(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i + 1)
      if semi > i and semi - i <= 10:
        let ent = s[i + 1 ..< semi]
        var rep = ""
        case ent
        of "amp": rep = "&"
        of "lt": rep = "<"
        of "gt": rep = ">"
        of "quot": rep = "\""
        of "apos": rep = "'"
        of "nbsp": rep = " "
        of "hellip": rep = "..."
        of "mdash": rep = "-"
        of "ndash": rep = "-"
        else:
          if ent.len > 1 and ent[0] == '#':
            try:
              let cp = if ent[1] in {'x', 'X'}: parseHexInt(ent[2 .. ^1]) else: parseInt(ent[1 .. ^1])
              rep = $Rune(cp)
            except ValueError: discard
        if rep.len > 0:
          result.add rep
          i = semi + 1
          continue
    result.add s[i]
    inc i

proc rawAttr(tag, name: string): string =
  let low = tag.toLowerAscii
  var p = low.find(name & "=")
  if p < 0: return ""
  p += name.len + 1
  if p >= tag.len: return ""
  let q = tag[p]
  if q in {'"', '\''}:
    let e = tag.find(q, p + 1)
    return decodeEntities(tag[p + 1 ..< (if e < 0: tag.len else: e)])
  var e = p
  while e < tag.len and tag[e] notin {' ', '>', '/'}: inc e
  decodeEntities(tag[p ..< e])

proc htmlToMarkdown*(html: string): string =
  var o = newStringOfCap(html.len)
  var inPre = false
  var skipUntil = ""
  var hrefs: seq[string]
  var i = 0
  let n = html.len
  proc nl(o: var string, k: int) =
    var have = 0
    var j = o.len - 1
    while j >= 0 and o[j] == '\n' and have < k: inc have; dec j
    for _ in have ..< k: o.add '\n'
  while i < n:
    if html[i] != '<':
      let j = html.find('<', i)
      let e = if j < 0: n else: j
      if skipUntil.len == 0:
        var txt = decodeEntities(html[i ..< e])
        if inPre: o.add txt
        else:
          txt = txt.replace('\n', ' ').replace('\t', ' ').replace('\r', ' ')
          while "  " in txt: txt = txt.replace("  ", " ")
          if o.len == 0 or o[^1] == '\n': txt = txt.strip(trailing = false)
          o.add txt
      i = e
      continue
    let e = html.find('>', i)
    if e < 0: break
    var tag = html[i + 1 ..< e]
    i = e + 1
    if tag.startsWith("!--"):
      let c = html.find("-->", i - tag.len - 2)
      i = if c < 0: n else: c + 3
      continue
    let closing = tag.startsWith("/")
    if closing: tag = tag[1 .. ^1]
    var name = ""
    for ch in tag:
      if ch in {' ', '\t', '\r', '\L', '/'}: break
      name.add ch.toLowerAscii
    if skipUntil.len > 0:
      if closing and name == skipUntil: skipUntil = ""
      continue
    case name
    of "script", "style":
      if not closing: skipUntil = name
    of "pre":
      if closing: (inPre = false; o.nl(1); o.add "```"; o.nl(2))
      else: (o.nl(2); o.add "```"; o.add '\n'; inPre = true)
    of "code":
      if not inPre: o.add '`'
    of "h1", "h2", "h3", "h4", "h5", "h6":
      o.nl(2)
      if not closing: o.add repeat('#', ord(name[1]) - ord('0')) & " "
    of "p", "div", "section", "article", "table", "tr", "ul", "ol", "figure", "header", "footer":
      o.nl(2)
    of "br":
      o.add '\n'
    of "li":
      if not closing: (o.nl(1); o.add "- ")
    of "blockquote":
      if not closing: (o.nl(2); o.add "> ") else: o.nl(2)
    of "strong", "b":
      o.add "**"
    of "em", "i":
      o.add "*"
    of "a":
      if closing:
        if hrefs.len > 0:
          let h = hrefs.pop
          if h.len > 0: o.add "](" & h & ")"
      else:
        let h = rawAttr(tag, "href")
        hrefs.add h
        if h.len > 0: o.add "["
    of "img":
      let alt = rawAttr(tag, "alt")
      o.add "[img" & (if alt.len > 0: ": " & alt else: "") & "]"
    else: discard
  # collapse 3+ newlines, trim
  var res = o.strip
  while "\n\n\n" in res: res = res.replace("\n\n\n", "\n\n")
  res

proc detectType*(title, link: string): FeedItemType =
  let t = title.toLowerAscii
  if "cve-" in t: return fitCVE
  if "/releases" in link or t.startsWith("release") or " release" in t or
     (t.len > 1 and t[0] == 'v' and t[1].isDigit): return fitReleaseNote
  fitArticle

proc teaserOf*(md: string): string =
  for line in md.splitLines:
    let l = line.strip
    if l.len > 0 and not l.startsWith("#") and not l.startsWith("```"):
      return l[0 ..< min(l.len, 200)]
