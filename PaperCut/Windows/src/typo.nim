## Typographic polish for feed text: language-aware quotes, apostrophes, dashes, ellipses,
## and removal of feed boilerplate ("Read full article", trailing "mehr", ...).
import std/[strutils, unicode]

proc looksGerman*(text: string): bool =
  ## Cheap language guess from function words.
  var german, english = 0
  let padded = " " & text.toLowerAscii[0 ..< min(text.len, 1500)] & " "
  for w in [" der ", " die ", " das ", " und ", " nicht ", " ist ", " mit ", " von ", " für ", " ein "]:
    german += padded.count(w)
  for w in [" the ", " and ", " of ", " is ", " to ", " that ", " with ", " for ", " in "]:
    english += padded.count(w)
  german >= english

proc smartQuotes*(text: string, german: bool): string =
  if '"' notin text and '\'' notin text and "..." notin text and " - " notin text: return text
  let (openD, closeD) = if german: ("„", "“") else: ("“", "”")
  let (openS, closeS) = if german: ("‚", "‘") else: ("‘", "’")
  let runes = text.toRunes
  result = newStringOfCap(text.len + 8)
  var i = 0
  while i < runes.len:
    let rune = runes[i]
    let prev = if i > 0: runes[i - 1] else: Rune(' ')
    let next = if i + 1 < runes.len: runes[i + 1] else: Rune(' ')
    let prevOpens = prev.isWhiteSpace or prev in [Rune('('), Rune('['), Rune(0x2014), Rune(0x2013), Rune(0x201E), Rune(0x201C), Rune('/')]
    if rune == Rune('"'):
      result.add(if prevOpens or i == 0: openD else: closeD)
    elif rune == Rune('\''):
      if prev.isAlpha and next.isAlpha: result.add "’"                      # don't, geht's
      elif prevOpens and next.isAlpha: result.add openS
      elif prev.isAlpha or prev == Rune('.') or prev == Rune(','): result.add closeS
      else: result.add "’"
    elif rune == Rune('.') and i + 2 < runes.len + 0 and runes[i + 1] == Rune('.') and runes[i + 2] == Rune('.'):
      result.add "…"
      i += 2
    elif rune == Rune('-') and prev == Rune(' ') and next == Rune(' '):
      result.add "–"
    else:
      result.add rune.toUTF8
    inc i

const BoilerParas = ["read full article", "comments", "read more", "continue reading", "weiterlesen",
                     "mehr lesen", "kommentare", "lesen sie mehr", "mehr", "zum artikel", "view comments",
                     "read the full article", "leave a comment", "share this article"]

proc cleanParagraph*(paragraph: string): string =
  var text = paragraph.strip()
  # trailing "mehr" link text (tagesschau, others): "… steuern. mehr"
  for suffix in [" mehr", " Mehr", " weiterlesen", " Weiterlesen", " Read more", " Continue reading"]:
    if text.endsWith(suffix) and text.len > suffix.len + 20:
      let character = text[text.len - suffix.len - 1]
      if character in {'.', '!', '?', '"', ':', ')'}: text = text[0 ..< text.len - suffix.len]
  # WordPress feed tails: "Der Beitrag X erschien zuerst auf Y." / "The post X appeared first on Y."
  let lowerText = text.toLowerAscii
  if (lowerText.startsWith("der beitrag ") and "erschien zuerst" in lowerText) or (lowerText.startsWith("the post ") and "appeared first" in lowerText):
    return ""
  if lowerText in BoilerParas: return ""
  text

proc cleanText*(text: string): string =
  ## Cleans every paragraph of a "\n\n"-separated text.
  var paras: seq[string]
  for paragraph in text.split("\n\n"):
    let cleaned = cleanParagraph paragraph
    if cleaned.len > 0: paras.add cleaned
  paras.join("\n\n")

proc typography*(text: string, german: bool): string =
  smartQuotes(text, german)
