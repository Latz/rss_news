## HTML page -> article body text (paragraphs joined by blank lines). Pure.
## Heuristic: drop script/style/nav/etc blocks, prefer <article>, collect <p>.
import std/[strutils, unicode]

const
  DropTags = ["script", "style", "noscript", "nav", "header", "footer", "aside",
    "form", "svg", "iframe", "figure", "template", "button", "select"]
  MinParagraph = 25

const Entities = {"amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
  "nbsp": " ", "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö",
  "Uuml": "Ü", "szlig": "ß", "ndash": "–", "mdash": "—", "hellip": "…",
  "laquo": "«", "raquo": "»", "ldquo": "“", "rdquo": "”", "lsquo": "‘",
  "rsquo": "’", "bdquo": "„", "euro": "€", "shy": ""}

func decodeEntities*(s: string): string =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let e = s.find(';', i + 1)
      if e > i and e - i <= 10:
        let name = s[i + 1 ..< e]
        var done = false
        if name.len > 1 and name[0] == '#':
          try:
            let code = if name[1] in {'x', 'X'}: parseHexInt(name[2 .. ^1])
                       else: parseInt(name[1 .. ^1])
            if code > 0 and code < 0x110000:
              result.add Rune(code).toUTF8
              done = true
          except ValueError: discard
        else:
          for (k, v) in Entities:
            if k == name:
              result.add v
              done = true
              break
        if done:
          i = e + 1
          continue
    result.add s[i]
    inc i

func removeBlocks(html, lower: string, tag: string): string =
  ## Cut <tag ...> ... </tag> (case-insensitive via the lowered copy).
  result = newStringOfCap(html.len)
  var i = 0
  let open = "<" & tag
  let close = "</" & tag & ">"
  while i < html.len:
    let p = lower.find(open, i)
    if p < 0:
      result.add html[i .. ^1]
      break
    let after = p + open.len
    if after < lower.len and lower[after] notin {' ', '>', '/', '\t', '\n', '\r'}:
      result.add html[i ..< after]            # e.g. <navigation>, not <nav>
      i = after
      continue
    result.add html[i ..< p]
    let e = lower.find(close, after)
    i = if e < 0: html.len else: e + close.len

func stripTags(s: string): string =
  var inTag = false
  for c in s:
    if c == '<': inTag = true
    elif c == '>' and inTag:
      inTag = false
      result.add ' '
    elif not inTag: result.add c

func collapse(s: string): string =
  var space = false
  for c in s:
    if c in Whitespace:
      space = true
    else:
      if space and result.len > 0: result.add ' '
      space = false
      result.add c

func removeComments(s: string): string =
  var i = 0
  while i < s.len:
    let p = s.find("<!--", i)
    if p < 0:
      result.add s[i .. ^1]
      return
    result.add s[i ..< p]
    let e = s.find("-->", p + 4)
    i = if e < 0: s.len else: e + 3

func extractText*(html: string): string =
  ## Article text, paragraphs separated by "\n\n". Empty when nothing usable.
  var h = removeComments(html)
  for t in DropTags: h = removeBlocks(h, h.toLowerAscii, t)
  let lower = h.toLowerAscii
  # prefer the <article> element when the page has one
  let a = lower.find("<article")
  if a >= 0:
    let e = lower.find("</article>", a)
    h = h[a ..< (if e < 0: h.len else: e)]
  let l2 = h.toLowerAscii
  var paras: seq[string]
  var i = 0
  while true:
    let p = l2.find("<p", i)
    if p < 0: break
    if p + 2 < l2.len and l2[p + 2] notin {' ', '>', '\t', '\n', '\r'}:
      i = p + 2
      continue
    let gt = l2.find('>', p)
    if gt < 0: break
    let e = l2.find("</p>", gt)
    let stop = if e < 0: h.len else: e
    let t = collapse(decodeEntities(stripTags(h[gt + 1 ..< stop])))
    if t.len >= MinParagraph: paras.add t
    i = if e < 0: h.len else: e + 4
  if paras.len == 0:                          # no usable <p>: whole page as text
    let t = collapse(decodeEntities(stripTags(h)))
    return if t.len >= MinParagraph: t else: ""
  paras.join("\n\n")
