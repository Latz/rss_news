## Deterministic (X, Y) placement of an article on the Perspective Matrix.
##   X in [-1, 1]  tone/framing:  sceptical / alarmist (-1) .. optimistic / constructive (+1)
##   Y in [0, 1]   structure:     opinion / rhetoric (0) .. data / facts (1)
## Formulas follow the spec; the tunable constants are collected below.
import std/[unicode, math, strutils]
import ./lexicon

const
  ToneGain = 1.7'f64        ## spec has no gain: raw sums over ~50 words are small, tanh would squash everything towards 0
  TitleBoost = 0.5'f64      ## extra weight of title terms (title counted 1.5x in the tone sum)
  AlarmPressure = 0.20'f64  ## FramingModifier contributions
  CapsPressure = 0.10'f64
  ExclPressure = 0.10'f64
  ConstrPressure = 0.15'f64
  Alpha = 0.20'f64          ## numbers
  Beta = 0.35'f64           ## direct quotes
  Gamma = 0.04'f64          ## named entities (cheap to hit, so low weight and a low cap)
  Delta = 0.50'f64          ## subjective adjectives
  Epsilon = 0.40'f64        ## rhetorical questions
  MaxNums = 12
  MaxEntities = 8

type
  Score* = object
    x*, y*: float32
    lang*: Lang
    # raw counts, exposed for tests and debugging
    tokens*, nums*, quotes*, entities*, opinion*, rhetorical*, alarm*, constructive*, caps*, excl*: int

  Tok = object
    orig, low: string
    capitalized, allCaps, sentStart: bool

proc tokenize(text: string): seq[Tok] =
  var i = 0
  var sentStart = true
  while i < text.len:
    var r: Rune
    let start = i
    fastRuneAt(text, i, r)
    if r.isAlpha:
      var j = i
      while j < text.len:
        var r2: Rune
        var k = j
        fastRuneAt(text, k, r2)
        if r2.isAlpha or (r2 == Rune('-') and k < text.len and text[k].isAlphaAscii):
          j = k
        else: break
      let w = text[start ..< j]
      var up = 0
      var letters = 0
      var first = true
      var cap = false
      for rr in w.runes:
        if rr.isAlpha:
          inc letters
          if rr.isUpper:
            inc up
            if first: cap = true
          first = false
      result.add Tok(orig: w, low: w.toLower, capitalized: cap, allCaps: letters >= 3 and up == letters,
                     sentStart: sentStart)
      sentStart = false
      i = j
    elif r == Rune('.') or r == Rune('!') or r == Rune('?') or r == Rune(':') or r == Rune('\n'):
      sentStart = true
    elif r == Rune('"') or r == Rune(0x201C) or r == Rune(0x201E) or r == Rune(0xBB):
      discard # an opening quote does not change sentence-start state

proc isDigit(c: char): bool = c in {'0' .. '9'}

proc countNumbers(text: string): int =
  ## Digit groups with inner separators (1.234,5  12:30  3/4  2024-05-01) count once.
  var i = 0
  while i < text.len:
    if text[i].isDigit:
      inc result
      inc i
      while i < text.len and (text[i].isDigit or
            (text[i] in {'.', ',', ':', '/', '-'} and i + 1 < text.len and text[i + 1].isDigit)):
        inc i
    else:
      inc i

proc countQuotes(text: string): int =
  ## Closed direct quotations of at least two words: "..." „..“ “..” »..«
  var i = 0
  var opener = Rune(0)
  var openAt = 0
  var closers: array[2, Rune]
  while i < text.len:
    var r: Rune
    let at = i
    fastRuneAt(text, i, r)
    if opener == Rune(0):
      if r == Rune('"'): opener = r; closers = [Rune('"'), Rune('"')]; openAt = i
      elif r == Rune(0x201E): opener = r; closers = [Rune(0x201C), Rune(0x201D)]; openAt = i
      elif r == Rune(0x201C): opener = r; closers = [Rune(0x201D), Rune(0x201D)]; openAt = i
      elif r == Rune(0xBB): opener = r; closers = [Rune(0xAB), Rune(0xAB)]; openAt = i
    elif r == closers[0] or r == closers[1]:
      let inner = text[openAt ..< at]
      var spaces = 0
      for c in inner:
        if c == ' ': inc spaces
      if spaces >= 1 and inner.len <= 600: inc result
      opener = Rune(0)

proc detectLang(toks: seq[Tok]): Lang =
  var de, en = 0
  for t in toks:
    if isStop(lgDe, t.low): inc de
    if isStop(lgEn, t.low): inc en
  if de > en: lgDe elif en > de: lgEn else: lgUnknown

proc isAcronym(t: Tok): bool = t.allCaps and t.orig.len <= 5

proc scoreText*(title, teaser, body: string): Score =
  let segs = [title, teaser, body]
  var toks: array[3, seq[Tok]]
  var all = 0
  for i in 0 .. 2:
    toks[i] = tokenize(segs[i])
    all += toks[i].len
  var merged = newSeqOfCap[Tok](all)
  for i in 0 .. 2: merged.add toks[i]
  result.lang = detectLang(merged)
  result.tokens = all

  var sum = 0.0'f64
  var prevCap = false
  for i in 0 .. 2:
    prevCap = false
    for t in toks[i]:
      var e: Entry
      let hit = lookup(result.lang, t.low, e)
      if hit:
        sum += float64(e.w) * (if i == 0: 1.0 + TitleBoost else: 1.0)
        if (e.flags and fAlarm) != 0: inc result.alarm
        if (e.flags and fConstr) != 0: inc result.constructive
        if (e.flags and fOpinion) != 0: inc result.opinion
      if hit and (e.flags and fEntity) != 0: inc result.entities
      elif isAcronym(t) and not isStop(result.lang, t.low): inc result.entities
      elif t.capitalized and not t.sentStart and not hit and
           (result.lang == lgEn or prevCap): inc result.entities
      if t.allCaps and t.orig.len >= 4 and not hit and i < 2: inc result.caps
      if isAmountWord(t.low): inc result.nums
      prevCap = t.capitalized and not t.sentStart

  for i in 0 .. 2:
    result.nums += countNumbers(segs[i])
    result.quotes += countQuotes(segs[i])
    for c in segs[i]:
      if c == '?': inc result.rhetorical
      if c == '!' and i < 2: inc result.excl

  # X: tone. FramingModifier amplifies alarmist framing of negative text (and damps alarmist
  # positives); constructive vocabulary does the opposite.
  let pressure = clamp(AlarmPressure * float64(result.alarm) + CapsPressure * float64(result.caps) +
                       ExclPressure * float64(max(0, result.excl - 1)) -
                       ConstrPressure * float64(result.constructive), -0.5, 2.0)
  let modifier = if sum < 0: 1.0 + pressure else: 1.0 - pressure
  let xRaw = sum / sqrt(float64(all) + 1.0) * ToneGain * clamp(modifier, 0.4, 3.0)
  result.x = float32(tanh(xRaw))

  # Y: fact density
  let nNum = float64(min(result.nums, MaxNums))
  let nEnt = float64(min(result.entities, MaxEntities))
  let num = Alpha * nNum + Beta * float64(result.quotes) + Gamma * nEnt
  let den = Delta * float64(result.opinion) + Epsilon * float64(result.rhetorical) + 1.0
  result.y = float32(clamp(num / den, 0.0, 1.0))
