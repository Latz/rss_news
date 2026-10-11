## Typographic polish for feed text: language-aware quotes, apostrophes, dashes, ellipses,
## and removal of feed boilerplate ("Read full article", trailing "mehr", ...).
import std/[strutils, unicode]

proc looksGerman*(s: string): bool =
  ## Cheap language guess from function words.
  var de, en = 0
  let l = " " & s.toLowerAscii[0 ..< min(s.len, 1500)] & " "
  for w in [" der ", " die ", " das ", " und ", " nicht ", " ist ", " mit ", " von ", " für ", " ein "]:
    de += l.count(w)
  for w in [" the ", " and ", " of ", " is ", " to ", " that ", " with ", " for ", " in "]:
    en += l.count(w)
  de >= en

proc smartQuotes*(s: string, german: bool): string =
  if '"' notin s and '\'' notin s and "..." notin s and " - " notin s: return s
  let (openD, closeD) = if german: ("„", "“") else: ("“", "”")
  let (openS, closeS) = if german: ("‚", "‘") else: ("‘", "’")
  let rs = s.toRunes
  result = newStringOfCap(s.len + 8)
  var i = 0
  while i < rs.len:
    let r = rs[i]
    let prev = if i > 0: rs[i - 1] else: Rune(' ')
    let next = if i + 1 < rs.len: rs[i + 1] else: Rune(' ')
    let prevOpens = prev.isWhiteSpace or prev in [Rune('('), Rune('['), Rune(0x2014), Rune(0x2013), Rune(0x201E), Rune(0x201C), Rune('/')]
    if r == Rune('"'):
      result.add(if prevOpens or i == 0: openD else: closeD)
    elif r == Rune('\''):
      if prev.isAlpha and next.isAlpha: result.add "’"                      # don't, geht's
      elif prevOpens and next.isAlpha: result.add openS
      elif prev.isAlpha or prev == Rune('.') or prev == Rune(','): result.add closeS
      else: result.add "’"
    elif r == Rune('.') and i + 2 < rs.len + 0 and rs[i + 1] == Rune('.') and rs[i + 2] == Rune('.'):
      result.add "…"
      i += 2
    elif r == Rune('-') and prev == Rune(' ') and next == Rune(' '):
      result.add "–"
    else:
      result.add r.toUTF8
    inc i

const BoilerParas = ["read full article", "comments", "read more", "continue reading", "weiterlesen",
                     "mehr lesen", "kommentare", "lesen sie mehr", "mehr", "zum artikel", "view comments",
                     "read the full article", "leave a comment", "share this article"]

proc cleanParagraph*(p: string): string =
  var q = p.strip()
  # trailing "mehr" link text (tagesschau, others): "… steuern. mehr"
  for suffix in [" mehr", " Mehr", " weiterlesen", " Weiterlesen", " Read more", " Continue reading"]:
    if q.endsWith(suffix) and q.len > suffix.len + 20:
      let c = q[q.len - suffix.len - 1]
      if c in {'.', '!', '?', '"', ':', ')'}: q = q[0 ..< q.len - suffix.len]
  # WordPress feed tails: "Der Beitrag X erschien zuerst auf Y." / "The post X appeared first on Y."
  let ql = q.toLowerAscii
  if (ql.startsWith("der beitrag ") and "erschien zuerst" in ql) or (ql.startsWith("the post ") and "appeared first" in ql):
    return ""
  if ql in BoilerParas: return ""
  q

proc cleanText*(s: string): string =
  ## Cleans every paragraph of a "\n\n"-separated text.
  var paras: seq[string]
  for p in s.split("\n\n"):
    let c = cleanParagraph p
    if c.len > 0: paras.add c
  paras.join("\n\n")

proc typography*(s: string, german: bool): string =
  smartQuotes(s, german)
