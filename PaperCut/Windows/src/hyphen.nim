## Heuristic soft-hyphenation (German-leaning, tolerable for English).
## Inserts U+00AD into long words so DirectWrite's justified text can break them instead of
## stretching the spaces. Deliberately conservative: a missed break is cheaper than a wrong one.
import std/unicode

proc isVowel(r: Rune): bool =
  case r
  of Rune('a'), Rune('e'), Rune('i'), Rune('o'), Rune('u'), Rune('y'),
     Rune('A'), Rune('E'), Rune('I'), Rune('O'), Rune('U'), Rune('Y'),
     Rune(0xE4), Rune(0xF6), Rune(0xFC), Rune(0xC4), Rune(0xD6), Rune(0xDC),
     Rune(0xE9), Rune(0xE8), Rune(0xE1), Rune(0xE0), Rune(0xED), Rune(0xF3), Rune(0xFA): true
  else: false

proc lower(r: Rune): Rune = unicode.toLower(r)

proc startsWith(w: seq[Rune], i: int, s: string): bool =
  var k = 0
  for c in s:
    if i + k >= w.len or lower(w[i + k]) != Rune(ord(c)): return false
    inc k
  true

const Onsets = ["pf", "kn", "gn", "pr", "pl", "tr", "fr", "gr", "br", "dr", "kr", "kl", "gl", "bl", "fl", "cl", "cr",
                "zw", "qu", "th", "ph", "ch", "ck", "schr", "schl", "schm", "schn", "schw", "sch", "spr", "spl",
                "str", "chr", "sk", "sc"]

proc isOnset(w: seq[Rune], st, e: int): bool =
  var t = ""
  for k in st ..< e: t.add lower(w[k]).toUTF8
  t in Onsets

const Prefixes = ["durch", "über", "unter", "zwischen", "gegen", "wieder", "hinter", "außer", "miss",
                  "voran", "nach", "vor", "auf", "aus", "mit", "zurück", "herbei"]
const Suffixes = ["heit", "keit", "schaft", "ungen", "ungs", "lich", "isch", "tion", "ment", "ismus"]

proc hyphenateWord(w: seq[Rune]): seq[Rune] =
  let n = w.len
  if n < 8: return w
  var cut = newSeq[bool](n + 1)
  # suffix boundaries
  for sfx in Suffixes:
    let p = n - sfx.len
    if p >= 3 and startsWith(w, p, sfx): cut[p] = true
  for pf in Prefixes:
    let p = pf.runeLen
    if p <= n - 4 and startsWith(w, 0, pf): cut[p] = true
  var i = 2
  while i <= n - 3:
    if isVowel(w[i - 1]) and not isVowel(w[i]):
      # consonant cluster [i, e) between two vowels: the longest valid German/English onset at its
      # right end starts the next syllable (Wa-gen-knecht, Krank-heits, Fens-ter, Kas-se, Spra-che)
      var e = i
      while e < n and not isVowel(w[e]): inc e
      if e >= n: break
      var s = e - 1
      for k in countdown(min(4, e - i), 2):
        if isOnset(w, e - k, e): s = e - k; break
      if s >= 2: cut[s] = true
      i = e
    inc i
  # no cut directly next to another cut, keep >= 3 letters on the right
  var lastCut = -10
  for p in 0 .. n:
    if cut[p]:
      if p - lastCut < 3 or n - p < 3 or p < 2: cut[p] = false
      else: lastCut = p
  for p in 0 ..< n:
    if cut[p]: result.add Rune(0xAD)
    result.add w[p]

proc putRune(s: var string, r: Rune) =
  ## UTF-8 encode without a temporary string.
  let c = int(r)
  if c < 0x80: s.add char(c)
  elif c < 0x800:
    s.add char(0xC0 or (c shr 6))
    s.add char(0x80 or (c and 0x3F))
  elif c < 0x10000:
    s.add char(0xE0 or (c shr 12))
    s.add char(0x80 or ((c shr 6) and 0x3F))
    s.add char(0x80 or (c and 0x3F))
  else:
    s.add char(0xF0 or (c shr 18))
    s.add char(0x80 or ((c shr 12) and 0x3F))
    s.add char(0x80 or ((c shr 6) and 0x3F))
    s.add char(0x80 or (c and 0x3F))

proc isLetter(r: Rune): bool =
  let c = int(r)
  if c < 0x80: (c >= 65 and c <= 90) or (c >= 97 and c <= 122)
  else: r.isAlpha

proc hyphenate*(s: string): string =
  ## Hyphenates every purely alphabetic run of >= 8 letters.
  result = newStringOfCap(s.len + s.len div 8)
  var word: seq[Rune]
  var i = 0
  while i < s.len:
    let c = ord(s[i])
    var r: Rune
    var n = 1
    if c < 0x80: r = Rune(c)
    else:
      fastRuneAt(s, i, r)
      n = 0                       # fastRuneAt advanced i itself
    if n == 1: inc i
    if isLetter(r): word.add r
    else:
      if word.len > 0:
        if word.len < 8:
          for w in word: putRune(result, w)
        else:
          for w in hyphenateWord(word): putRune(result, w)
        word.setLen 0
      putRune(result, r)
  if word.len > 0:
    for w in hyphenateWord(word): putRune(result, w)
