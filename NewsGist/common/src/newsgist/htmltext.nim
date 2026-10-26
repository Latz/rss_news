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

func decodeEntities*(text: string): string =
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    if text[i] == '&':
      let endPos = text.find(';', i + 1)
      if endPos > i and endPos - i <= 10:
        let name = text[i + 1 ..< endPos]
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
          i = endPos + 1
          continue
    result.add text[i]
    inc i

func removeBlocks(html, lower: string, tag: string): string =
  ## Cut <tag ...> ... </tag> (case-insensitive via the lowered copy).
  result = newStringOfCap(html.len)
  var i = 0
  let open = "<" & tag
  let close = "</" & tag & ">"
  while i < html.len:
    let position = lower.find(open, i)
    if position < 0:
      result.add html[i .. ^1]
      break
    let after = position + open.len
    if after < lower.len and lower[after] notin {' ', '>', '/', '\t', '\n', '\r'}:
      result.add html[i ..< after]            # e.g. <navigation>, not <nav>
      i = after
      continue
    result.add html[i ..< position]
    let endPos = lower.find(close, after)
    i = if endPos < 0: html.len else: endPos + close.len

func stripTags(text: string): string =
  var inTag = false
  for character in text:
    if character == '<': inTag = true
    elif character == '>' and inTag:
      inTag = false
      result.add ' '
    elif not inTag: result.add character

func collapse(text: string): string =
  var space = false
  for character in text:
    if character in Whitespace:
      space = true
    else:
      if space and result.len > 0: result.add ' '
      space = false
      result.add character

func removeComments(text: string): string =
  var i = 0
  while i < text.len:
    let position = text.find("<!--", i)
    if position < 0:
      result.add text[i .. ^1]
      return
    result.add text[i ..< position]
    let endPos = text.find("-->", position + 4)
    i = if endPos < 0: text.len else: endPos + 3

func extractText*(html: string): string =
  ## Article text, paragraphs separated by "\n\n". Empty when nothing usable.
  var h = removeComments(html)
  for tag in DropTags: h = removeBlocks(h, h.toLowerAscii, tag)
  let lower = h.toLowerAscii
  # prefer the <article> element when the page has one
  let articleStart = lower.find("<article")
  if articleStart >= 0:
    let endPos = lower.find("</article>", articleStart)
    h = h[articleStart ..< (if endPos < 0: h.len else: endPos)]
  let lowered = h.toLowerAscii
  var paras: seq[string]
  var i = 0
  while true:
    let position = lowered.find("<p", i)
    if position < 0: break
    if position + 2 < lowered.len and lowered[position + 2] notin {' ', '>', '\t', '\n', '\r'}:
      i = position + 2
      continue
    let closeBracket = lowered.find('>', position)
    if closeBracket < 0: break
    let endPos = lowered.find("</p>", closeBracket)
    let stop = if endPos < 0: h.len else: endPos
    let tag = collapse(decodeEntities(stripTags(h[closeBracket + 1 ..< stop])))
    if tag.len >= MinParagraph: paras.add tag
    i = if endPos < 0: h.len else: endPos + 4
  if paras.len == 0:                          # no usable <p>: whole page as text
    let tag = collapse(decodeEntities(stripTags(h)))
    return if tag.len >= MinParagraph: tag else: ""
  paras.join("\n\n")
