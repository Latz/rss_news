## HTML -> Markdown for article bodies, plus the small helpers around it (type guess, teaser).
import std/[strutils, unicode]
import ../model/types

proc decodeEntities*(text: string): string =
  if '&' notin text: return text
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    if text[i] == '&':
      let semi = text.find(';', i + 1)
      if semi > i and semi - i <= 10:
        let ent = text[i + 1 ..< semi]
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
              let codepoint = if ent[1] in {'x', 'X'}: parseHexInt(ent[2 .. ^1]) else: parseInt(ent[1 .. ^1])
              rep = $Rune(codepoint)
            except ValueError: discard
        if rep.len > 0:
          result.add rep
          i = semi + 1
          continue
    result.add text[i]
    inc i

proc rawAttr(tag, name: string): string =
  let low = tag.toLowerAscii
  var position = low.find(name & "=")
  if position < 0: return ""
  position += name.len + 1
  if position >= tag.len: return ""
  let quote = tag[position]
  if quote in {'"', '\''}:
    let endPos = tag.find(quote, position + 1)
    return decodeEntities(tag[position + 1 ..< (if endPos < 0: tag.len else: endPos)])
  var endPos = position
  while endPos < tag.len and tag[endPos] notin {' ', '>', '/'}: inc endPos
  decodeEntities(tag[position ..< endPos])

proc htmlToMarkdown*(html: string): string =
  var output = newStringOfCap(html.len)
  var inPre = false
  var skipUntil = ""
  var hrefs: seq[string]
  var i = 0
  let n = html.len
  proc nl(output: var string, k: int) =
    var have = 0
    var j = output.len - 1
    while j >= 0 and output[j] == '\n' and have < k: inc have; dec j
    for _ in have ..< k: output.add '\n'
  while i < n:
    if html[i] != '<':
      let j = html.find('<', i)
      let endPos = if j < 0: n else: j
      if skipUntil.len == 0:
        var txt = decodeEntities(html[i ..< endPos])
        if inPre: output.add txt
        else:
          txt = txt.replace('\n', ' ').replace('\t', ' ').replace('\r', ' ')
          while "  " in txt: txt = txt.replace("  ", " ")
          if output.len == 0 or output[^1] == '\n': txt = txt.strip(trailing = false)
          output.add txt
      i = endPos
      continue
    let endPos = html.find('>', i)
    if endPos < 0: break
    var tag = html[i + 1 ..< endPos]
    i = endPos + 1
    if tag.startsWith("!--"):
      let commentEnd = html.find("-->", i - tag.len - 2)
      i = if commentEnd < 0: n else: commentEnd + 3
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
      if closing: (inPre = false; output.nl(1); output.add "```"; output.nl(2))
      else: (output.nl(2); output.add "```"; output.add '\n'; inPre = true)
    of "code":
      if not inPre: output.add '`'
    of "h1", "h2", "h3", "h4", "h5", "h6":
      output.nl(2)
      if not closing: output.add repeat('#', ord(name[1]) - ord('0')) & " "
    of "p", "div", "section", "article", "table", "tr", "ul", "ol", "figure", "header", "footer":
      output.nl(2)
    of "br":
      output.add '\n'
    of "li":
      if not closing: (output.nl(1); output.add "- ")
    of "blockquote":
      if not closing: (output.nl(2); output.add "> ") else: output.nl(2)
    of "strong", "b":
      output.add "**"
    of "em", "i":
      output.add "*"
    of "a":
      if closing:
        if hrefs.len > 0:
          let h = hrefs.pop
          if h.len > 0: output.add "](" & h & ")"
      else:
        let h = rawAttr(tag, "href")
        hrefs.add h
        if h.len > 0: output.add "["
    of "img":
      let alt = rawAttr(tag, "alt")
      output.add "[img" & (if alt.len > 0: ": " & alt else: "") & "]"
    else: discard
  # collapse 3+ newlines, trim
  var res = output.strip
  while "\n\n\n" in res: res = res.replace("\n\n\n", "\n\n")
  res

proc detectType*(title, link: string): FeedItemType =
  let lowered = title.toLowerAscii
  if "cve-" in lowered: return fitCVE
  if "/releases" in link or lowered.startsWith("release") or " release" in lowered or
     (lowered.len > 1 and lowered[0] == 'v' and lowered[1].isDigit): return fitReleaseNote
  fitArticle

proc teaserOf*(markdown: string): string =
  for line in markdown.splitLines:
    let trimmed = line.strip
    if trimmed.len > 0 and not trimmed.startsWith("#") and not trimmed.startsWith("```"):
      return trimmed[0 ..< min(trimmed.len, 200)]
