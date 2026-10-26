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
    var rune: Rune
    let start = i
    fastRuneAt(text, i, rune)
    if rune.isAlpha:
      var j = i
      while j < text.len:
        var nextRune: Rune
        var k = j
        fastRuneAt(text, k, nextRune)
        if nextRune.isAlpha or (nextRune == Rune('-') and k < text.len and text[k].isAlphaAscii):
          j = k
        else: break
      let w = text[start ..< j]
      var upperCount = 0
      var letters = 0
      var first = true
      var cap = false
      for innerRune in w.runes:
        if innerRune.isAlpha:
          inc letters
          if innerRune.isUpper:
            inc upperCount
            if first: cap = true
          first = false
      result.add Tok(orig: w, low: w.toLower, capitalized: cap, allCaps: letters >= 3 and upperCount == letters,
                     sentStart: sentStart)
      sentStart = false
      i = j
    elif rune == Rune('.') or rune == Rune('!') or rune == Rune('?') or rune == Rune(':') or rune == Rune('\n'):
      sentStart = true
    elif rune == Rune('"') or rune == Rune(0x201C) or rune == Rune(0x201E) or rune == Rune(0xBB):
      discard # an opening quote does not change sentence-start state

proc isDigit(character: char): bool = character in {'0' .. '9'}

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
    var rune: Rune
    let position = i
    fastRuneAt(text, i, rune)
    if opener == Rune(0):
      if rune == Rune('"'): opener = rune; closers = [Rune('"'), Rune('"')]; openAt = i
      elif rune == Rune(0x201E): opener = rune; closers = [Rune(0x201C), Rune(0x201D)]; openAt = i
      elif rune == Rune(0x201C): opener = rune; closers = [Rune(0x201D), Rune(0x201D)]; openAt = i
      elif rune == Rune(0xBB): opener = rune; closers = [Rune(0xAB), Rune(0xAB)]; openAt = i
    elif rune == closers[0] or rune == closers[1]:
      let inner = text[openAt ..< position]
      var spaces = 0
      for character in inner:
        if character == ' ': inc spaces
      if spaces >= 1 and inner.len <= 600: inc result
      opener = Rune(0)

proc detectLang(toks: seq[Tok]): Lang =
  var german, english = 0
  for token in toks:
    if isStop(lgDe, token.low): inc german
    if isStop(lgEn, token.low): inc english
  if german > english: lgDe elif english > german: lgEn else: lgUnknown

proc isAcronym(token: Tok): bool = token.allCaps and token.orig.len <= 5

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
    for token in toks[i]:
      var entry: Entry
      let hit = lookup(result.lang, token.low, entry)
      if hit:
        sum += float64(entry.w) * (if i == 0: 1.0 + TitleBoost else: 1.0)
        if (entry.flags and fAlarm) != 0: inc result.alarm
        if (entry.flags and fConstr) != 0: inc result.constructive
        if (entry.flags and fOpinion) != 0: inc result.opinion
      if hit and (entry.flags and fEntity) != 0: inc result.entities
      elif isAcronym(token) and not isStop(result.lang, token.low): inc result.entities
      elif token.capitalized and not token.sentStart and not hit and
           (result.lang == lgEn or prevCap): inc result.entities
      if token.allCaps and token.orig.len >= 4 and not hit and i < 2: inc result.caps
      if isAmountWord(token.low): inc result.nums
      prevCap = token.capitalized and not token.sentStart

  for i in 0 .. 2:
    result.nums += countNumbers(segs[i])
    result.quotes += countQuotes(segs[i])
    for character in segs[i]:
      if character == '?': inc result.rhetorical
      if character == '!' and i < 2: inc result.excl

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
