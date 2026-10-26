## Abbreviation-safe sentence splitter (German + English) and word tokenizer. Pure.
import std/[strutils, unicode]

const Abbreviations = ["z", "b", "d", "h", "u", "a", "o", "v", "s", "ca", "dr",
  "nr", "prof", "bzw", "usw", "etc", "vgl", "ggf", "sog", "evtl", "inkl", "tel",
  "str", "st", "mrd", "mio", "abs", "abb", "jh", "hr", "fr", "mr", "mrs", "ms",
  "mt", "jr", "sr", "vs", "inc", "ltd", "co", "corp", "no", "fig", "approx",
  "dipl", "ing", "mag", "geb", "ggü", "zzgl", "ca", "al", "sen", "gen", "rep",
  "gov", "lt", "col", "sgt", "rev", "bsp", "min", "max", "ebd", "ff"]

const Closers = ["\"", "'", ")", "]", "\xE2\x80\x9D", "\xE2\x80\x9C", "\xC2\xBB",
  "\xC2\xAB", "\xE2\x80\x99", "\xE2\x80\x98"]
const OpenQuotes = ["\"", "'", "(", "[", "\xE2\x80\x9E", "\xE2\x80\x9C", "\xC2\xBB",
  "\xC2\xAB", "\xE2\x80\x98"]

func isAbbreviation(word: string): bool =
  var w = word.toLowerAscii
  w = w.strip(chars = {'(', '[', '"', '\''})
  if w.len == 0: return false
  let dot = w.rfind('.')
  if dot >= 0: w = w[dot + 1 .. ^1]       # "z.B" -> "b", "u.a" -> "a"
  if w.len == 0: return true
  if w.len == 1 and w[0].isAlphaAscii: return true
  if w.len <= 2 and w.allCharsInSet(Digits): return true   # ordinal "3. Mai"
  w in Abbreviations

func matchAt(text: string, i: int, opts: openArray[string]): int =
  ## Length of the first option matching s at i, else 0.
  for option in opts:
    if i + option.len <= text.len and text.substr(i, i + option.len - 1) == option: return option.len

func startsSentence(text: string, k: int): bool =
  if k >= text.len: return true
  let character = text[k]
  if character.isUpperAscii or character in Digits: return true
  if character.ord < 0x80: return matchAt(text, k, OpenQuotes) > 0
  if matchAt(text, k, OpenQuotes) > 0: return true
  text.runeAt(k).isUpper

func splitSentences*(text: string): seq[Slice[int]] =
  ## Byte spans of the sentences, trimmed, in order. A boundary is . ! ? (plus
  ## closing quotes/brackets) followed by whitespace and a capital, digit or
  ## opening quote, unless the word before the dot is an abbreviation. A blank
  ## line always ends a sentence (headlines and list items carry no period).
  let n = text.len
  var start = 0            # start of the current sentence
  var wordStart = 0
  var i = 0

  template emit(startPos, stopPos: int) =   # [a, b) trimmed
    var lo = startPos
    var hi = stopPos
    while lo < hi and text[lo] in Whitespace: inc lo
    while hi > lo and text[hi - 1] in Whitespace: dec hi
    if hi > lo: result.add lo .. hi - 1

  while i < n:
    let character = text[i]
    if character in Whitespace:
      # paragraph break: two newlines separated only by blanks
      if character == '\n':
        var j = i + 1
        while j < n and text[j] in {' ', '\t', '\r'}: inc j
        if j < n and text[j] == '\n':
          emit(start, i)
          while j < n and text[j] in Whitespace: inc j
          start = j
          wordStart = j
          i = j
          continue
      wordStart = i + 1
    elif character in {'.', '!', '?'}:
      var j = i + 1
      while j < n and text[j] in {'.', '!', '?'}: inc j   # "?!" and "..."
      while j < n:
        let closerLength = matchAt(text, j, Closers)
        if closerLength == 0: break
        j += closerLength
      if j >= n:
        emit(start, n)
        start = n
        i = n
        continue
      if text[j] in Whitespace:
        var k = j
        while k < n and text[k] in Whitespace: inc k
        let abbr = character == '.' and j == i + 1 and isAbbreviation(text[wordStart ..< i])
        if startsSentence(text, k) and not abbr:
          emit(start, j)
          start = k
          wordStart = k
          i = k
          continue
      i = j - 1
    inc i
  if start < n: emit(start, n)

iterator wordsLower*(text: string): string =
  ## Lower-cased words (letters/digits; inner ' and - kept), UTF-8 aware.
  ## ASCII bytes take a fast path; only multi-byte sequences decode runes.
  var cur = newStringOfCap(24)
  var i = 0
  while i < text.len:
    let character = text[i]
    if character.ord < 0x80:
      inc i
      if character.isAlphaNumeric: cur.add character.toLowerAscii
      elif cur.len > 0 and character in {'-', '\''}: cur.add character
      elif cur.len > 0:
        let w = cur.strip(chars = {'-', '\''})
        cur.setLen 0
        if w.len > 0: yield w
    else:
      var rune: Rune
      fastRuneAt(text, i, rune)
      if rune.isAlpha: cur.add rune.toLower.toUTF8
      elif cur.len > 0:
        let w = cur.strip(chars = {'-', '\''})
        cur.setLen 0
        if w.len > 0: yield w
  let w = cur.strip(chars = {'-', '\''})
  if w.len > 0: yield w

func wordCount*(text: string): int =
  for w in text.wordsLower: inc result
