## Heuristic soft-hyphenation (German-leaning, tolerable for English).
## Inserts U+00AD into long words so DirectWrite's justified text can break them instead of
## stretching the spaces. Deliberately conservative: a missed break is cheaper than a wrong one.
import std/unicode

proc isVowel(rune: Rune): bool =
  case rune
  of Rune('a'), Rune('e'), Rune('i'), Rune('o'), Rune('u'), Rune('y'),
     Rune('A'), Rune('E'), Rune('I'), Rune('O'), Rune('U'), Rune('Y'),
     Rune(0xE4), Rune(0xF6), Rune(0xFC), Rune(0xC4), Rune(0xD6), Rune(0xDC),
     Rune(0xE9), Rune(0xE8), Rune(0xE1), Rune(0xE0), Rune(0xED), Rune(0xF3), Rune(0xFA): true
  else: false

proc lower(rune: Rune): Rune = unicode.toLower(rune)

proc startsWith(w: seq[Rune], i: int, text: string): bool =
  var k = 0
  for character in text:
    if i + k >= w.len or lower(w[i + k]) != Rune(ord(character)): return false
    inc k
  true

const Onsets = ["pf", "kn", "gn", "pr", "pl", "tr", "fr", "gr", "br", "dr", "kr", "kl", "gl", "bl", "fl", "cl", "cr",
                "zw", "qu", "th", "ph", "ch", "ck", "schr", "schl", "schm", "schn", "schw", "sch", "spr", "spl",
                "str", "chr", "sk", "sc"]

proc isOnset(w: seq[Rune], start, stop: int): bool =
  var hyphenated = ""
  for k in start ..< stop: hyphenated.add lower(w[k]).toUTF8
  hyphenated in Onsets

const Prefixes = ["durch", "über", "unter", "zwischen", "gegen", "wieder", "hinter", "außer", "miss",
                  "voran", "nach", "vor", "auf", "aus", "mit", "zurück", "herbei"]
const Suffixes = ["heit", "keit", "schaft", "ungen", "ungs", "lich", "isch", "tion", "ment", "ismus"]

proc hyphenateWord(w: seq[Rune]): seq[Rune] =
  let n = w.len
  if n < 8: return w
  var cut = newSeq[bool](n + 1)
  # suffix boundaries
  for sfx in Suffixes:
    let prefixEnd = n - sfx.len
    if prefixEnd >= 3 and startsWith(w, prefixEnd, sfx): cut[prefixEnd] = true
  for prefix in Prefixes:
    let prefixEnd = prefix.runeLen
    if prefixEnd <= n - 4 and startsWith(w, 0, prefix): cut[prefixEnd] = true
  var i = 2
  while i <= n - 3:
    if isVowel(w[i - 1]) and not isVowel(w[i]):
      # consonant cluster [i, e) between two vowels: the longest valid German/English onset at its
      # right end starts the next syllable (Wa-gen-knecht, Krank-heits, Fens-ter, Kas-se, Spra-che)
      var stop = i
      while stop < n and not isVowel(w[stop]): inc stop
      if stop >= n: break
      var suffix = stop - 1
      for k in countdown(min(4, stop - i), 2):
        if isOnset(w, stop - k, stop): suffix = stop - k; break
      if suffix >= 2: cut[suffix] = true
      i = stop
    inc i
  # no cut directly next to another cut, keep >= 3 letters on the right
  var lastCut = -10
  for prefixEnd in 0 .. n:
    if cut[prefixEnd]:
      if prefixEnd - lastCut < 3 or n - prefixEnd < 3 or prefixEnd < 2: cut[prefixEnd] = false
      else: lastCut = prefixEnd
  for prefixEnd in 0 ..< n:
    if cut[prefixEnd]: result.add Rune(0xAD)
    result.add w[prefixEnd]

proc putRune(text: var string, rune: Rune) =
  ## UTF-8 encode without a temporary string.
  let character = int(rune)
  if character < 0x80: text.add char(character)
  elif character < 0x800:
    text.add char(0xC0 or (character shr 6))
    text.add char(0x80 or (character and 0x3F))
  elif character < 0x10000:
    text.add char(0xE0 or (character shr 12))
    text.add char(0x80 or ((character shr 6) and 0x3F))
    text.add char(0x80 or (character and 0x3F))
  else:
    text.add char(0xF0 or (character shr 18))
    text.add char(0x80 or ((character shr 12) and 0x3F))
    text.add char(0x80 or ((character shr 6) and 0x3F))
    text.add char(0x80 or (character and 0x3F))

proc isLetter(rune: Rune): bool =
  let character = int(rune)
  if character < 0x80: (character >= 65 and character <= 90) or (character >= 97 and character <= 122)
  else: rune.isAlpha

proc hyphenate*(text: string): string =
  ## Hyphenates every purely alphabetic run of >= 8 letters.
  result = newStringOfCap(text.len + text.len div 8)
  var word: seq[Rune]
  var i = 0
  while i < text.len:
    let character = ord(text[i])
    var rune: Rune
    var n = 1
    if character < 0x80: rune = Rune(character)
    else:
      fastRuneAt(text, i, rune)
      n = 0                       # fastRuneAt advanced i itself
    if n == 1: inc i
    if isLetter(rune): word.add rune
    else:
      if word.len > 0:
        if word.len < 8:
          for w in word: putRune(result, w)
        else:
          for w in hyphenateWord(word): putRune(result, w)
        word.setLen 0
      putRune(result, rune)
  if word.len > 0:
    for w in hyphenateWord(word): putRune(result, w)
