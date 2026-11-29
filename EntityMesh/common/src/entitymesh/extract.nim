## Rule-based named-entity and relation extraction for English and German news text. No models, no allocation
## beyond the result: tokenise, group capitalised runs, classify them (alias tables, name lists, suffix words),
## resolve lone surnames/short names to the full names of the same article, then derive relations per sentence.
##
## Precision is preferred over recall: German capitalises every noun, so a run is only accepted when something
## besides the capital letter speaks for it (a list entry, an organisation/law word, a first name, a title, a
## speech verb, a legal form, or - for guesses in German text - a second mention).
import std/[strutils, unicode, tables, sets, algorithm, sequtils]
import ./[model, gazetteer]

type
  Tok = object
    s, lower: string
    lo, hi: int                  ## byte span in the field text
    sent: int
    cap, acro, mixed, num: bool
    sentStart, gapOk, poss: bool ## poss: ended in a possessive "s"; gapOk: only blanks between this token and the previous one

  Occ = object
    name, alias: string
    kind: EntityType
    guess: bool
    sent, lo, hi, field: int

  Lang = enum lEn, lDe

const
  MaxBodyBytes = 8000
  MaxEntities = 14
  MaxRunTokens = 5
  abbreviations = ["mr", "mrs", "ms", "dr", "prof", "st", "inc", "corp", "ltd", "co", "sen", "rep", "gov", "jr",
                   "sr", "vs", "bzw", "ca", "nr", "u.s", "z.b", "d.h", "u.a", "ggf", "etc", "gen", "no"]
  connectors = ["of", "von", "van", "de", "der", "den", "du", "la", "le", "del", "di", "da", "zu", "zur", "&", "bin", "al", "el"]
  deMarkers = ["der", "die", "das", "und", "ist", "nicht", "mit", "für", "auf", "eine", "ein", "sich", "von", "dem", "den", "wird", "auch", "sind"]
  enMarkers = ["the", "and", "of", "to", "is", "in", "for", "that", "with", "was", "are", "has", "have", "said"]

# ---- tokenizer ------------------------------------------------------------------------------------------------

proc isWordRune(rune: Rune): bool = rune.isAlpha or (int(rune) >= 48 and int(rune) <= 57)

proc isDottedAbbr(text: string): bool =
  ## "U", "U.S", "z.B": single letters separated by dots
  if text.len == 0: return false
  for k, ch in text:
    if k mod 2 == 0:
      if ch notin {'a'..'z', 'A'..'Z'}: return false
    elif ch != '.': return false
  text.len mod 2 == 1

proc asciiAlphaAt(text: string, i: int): bool = i >= 0 and i < text.len and text[i] in {'a'..'z', 'A'..'Z'}

proc makeTok(text: string, lo, hiIn, sent: int, atStart: bool, prevEnd: int): Tok =
  var hi = hiIn
  var source = text[lo ..< hi]
  # possessives: "Scholz's" / "Scholz’s"
  if source.len > 3 and source.endsWith("'s"): source.setLen(source.len - 2); hi -= 2
  elif source.len > 5 and source.endsWith("\xE2\x80\x99s"): source.setLen(source.len - 4); hi -= 4
  # "AfD-Politiker": the name in front of a hyphen is the entity, the rest is a common noun
  let dash = source.find('-')
  if dash > 1 and dash < source.len - 1:
    let head = source[0 ..< dash]
    if lookupAlias(head, head.allIt(it in {'A' .. 'Z'}))[0]:
      source.setLen(dash)
      hi = lo + dash
  result.s = source
  result.lo = lo
  result.hi = hi
  result.sent = sent
  result.sentStart = atStart
  result.lower = unicode.toLower(source).replace("\xE2\x80\x99", "'")
  var upper, lowerN, letters = 0
  var firstUpper, innerUpper = false
  var first = true
  var prevLower = false
  for rune in source.runes:
    if rune.isAlpha:
      inc letters
      if rune.isUpper:
        inc upper
        if first: firstUpper = true
        elif prevLower: innerUpper = true
        prevLower = false
      else:
        inc lowerN
        prevLower = true
    else:
      prevLower = false
    if first: result.num = int(rune) >= 48 and int(rune) <= 57
    first = false
  result.cap = firstUpper
  result.acro = letters >= 2 and lowerN == 0 and upper >= 2
  result.mixed = innerUpper and lowerN > 0
  if '-' in source and not result.acro:
    # "Saudi-led", "U.S.-based": a lower-case part after the hyphen makes it an adjective, not a name
    for part in source.split('-')[1 .. ^1]:
      if part.len > 0 and part[0] in {'a' .. 'z'}:
        result.cap = false
        result.mixed = false
        break
  var gap = true
  if prevEnd < 0 or lo <= prevEnd: gap = false
  else:
    for k in prevEnd ..< lo:
      if text[k] notin {' ', '\t'}: gap = false; break
  result.gapOk = gap

proc tokenize(text: string, sentBase: int, toks: var seq[Tok]): int =
  ## Appends the tokens of `text`; returns the next free sentence index.
  var i = 0
  var sent = sentBase
  var atStart = true
  var prevEnd = -1
  var sawToken = false
  let n = text.len
  while i < n:
    var j = i
    var rune: Rune
    fastRuneAt(text, j, rune, true)
    if isWordRune(rune):
      var e = j
      while e < n:
        var e2 = e
        var r2: Rune
        fastRuneAt(text, e2, r2, true)
        if isWordRune(r2):
          e = e2
          continue
        let ch = text[e]
        if ch == '-' or ch == '\'' or int(r2) == 0x2019:
          if e2 < n:
            var e3 = e2
            var r3: Rune
            fastRuneAt(text, e3, r3, true)
            if isWordRune(r3):
              e = e3
              continue
          break
        elif ch in {'.', ','} and e > i and text[e - 1] in {'0'..'9'} and e + 1 < n and text[e + 1] in {'0'..'9'}:
          e += 2
          continue
        elif ch == '.' and isDottedAbbr(text[i ..< e]):
          if asciiAlphaAt(text, e + 1) and not asciiAlphaAt(text, e + 2):
            e += 1
            continue
          if e - i >= 3:                       # "U.S." keeps its final dot
            e += 1
          break
        break
      toks.add makeTok(text, i, e, sent, atStart, prevEnd)
      atStart = false
      sawToken = true
      prevEnd = toks[^1].hi
      i = e
      continue
    let character = text[i]
    case character
    of '.', '!', '?':
      let nextOk = j >= n or text[j] in {' ', '\t', '\n', '\r', '"', '\''} or (j + 1 < n and text[j] == '\xE2' and text[j + 1] == '\x80')
      var abbrev = false
      if toks.len > 0 and toks[^1].hi == i and sawToken:
        let token = toks[^1]
        abbrev = token.lower in abbreviations or (token.s.len == 1 and token.cap)
      if nextOk and not abbrev and sawToken:
        inc sent
        atStart = true
        sawToken = false
    of '\n':
      if sawToken:
        inc sent
        sawToken = false
      atStart = true
    of ':', '"':
      atStart = true
    of '&':
      toks.add Tok(s: "&", lower: "&", lo: i, hi: i + 1, sent: sent, gapOk: prevEnd >= 0 and prevEnd < i and
                   text[prevEnd ..< i].allCharsInSet({' ', '\t'}))
      prevEnd = i + 1
      sawToken = true
    else:
      if int(rune) in [0x201E, 0x201C, 0x00AB, 0x2013, 0x2014]: atStart = true
    i = j
  if sawToken: inc sent
  sent

# ---- classification -------------------------------------------------------------------------------------------

type
  Ctx = object
    toks: seq[Tok]
    lang: Lang
    titleCase: HashSet[int]      ## sentences written in Title Case (capitals mean nothing there)
    titleSents: HashSet[int]     ## sentences of the headline

proc capish(token: Tok): bool = token.cap or token.mixed or token.acro

proc isConnector(token: Tok): bool = token.lower in connectors and not token.cap

proc speechNear(context: Ctx, a, b: int): bool =
  ## a speech verb right before or after the run [a, b)
  if a > 0 and context.toks[a - 1].sent == context.toks[a].sent and context.toks[a - 1].lower in speechVerbs: return true
  if b < context.toks.len and context.toks[b].sent == context.toks[b - 1].sent and context.toks[b].lower in speechVerbs: return true
  if b + 1 < context.toks.len and context.toks[b].s == "," and context.toks[b + 1].sent == context.toks[b - 1].sent and
     context.toks[b + 1].lower in speechVerbs: return true
  false

proc joinToks(toks: seq[Tok], a, b: int): string =
  for k in a ..< b:
    if k > a: result.add ' '
    result.add toks[k].s

const nameParticles = ["von", "zu", "zur", "van", "de", "da", "du", "di", "del", "bin", "al", "el"]
  ## connectors of personal names ("Ursula von der Leyen"); "of", "der", "la" ... also join organisations and titles

proc isFirstName(token: Tok): bool =
  ## "Ursula", "Karl-Theodor"
  token.lower in firstNames or (token.lower.find('-') > 0 and token.lower.split('-').allIt(it in firstNames))

proc particleBridges(context: Ctx, k, e: int): bool =
  ## toks[e] is a connector inside the run that starts at k. A name particle joins only a noble / foreign personal name
  ## ("Ursula von der Leyen", "Friedrich Karl von Hohenzollern", a listed name): "Rücktritt von Bärbel Bas",
  ## "Sieg von Bayern München" and "Ulrich Siegmund von Sachsen-Anhalt" are two things.
  let toks = context.toks
  if toks[e].lower notin nameParticles: return true
  var allFirst = true
  for q in k ..< e:
    if not (isFirstName(toks[q]) or isConnector(toks[q])): allFirst = false
  if allFirst: return true
  var last = e + 1
  while last + 1 < toks.len and isConnector(toks[last]): inc last      # "von der Leyen"
  lookupAlias(joinToks(toks, k, last + 1), false)[0]

proc isPlainName(token: Tok): bool =
  ## a capitalised word that can be part of a person name
  token.cap and not token.acro and not token.num and token.lower notin stopWords and token.lower notin nonEntity and
    not token.s.anyIt(it.isDigit)

type RunKind = enum crNone, crOcc, crSingle

const NewPlaces = ["york", "england", "zealand", "jersey", "mexico", "orleans", "delhi", "hampshire", "south",
                   "guinea", "haven", "brunswick", "caledonia"]   ## "New" before these is part of the name

proc newPlace(toks: seq[Tok], a, b: int): bool =
  ## toks[a] is "New" and starts a place name ("New York Knicks", "New England Patriots"): it is no stop word there.
  toks[a].lower == "new" and a + 1 < b and toks[a + 1].cap and toks[a + 1].lower in NewPlaces

proc trimRun(context: Ctx, a, b: var int, keepAdjectives: bool, titleCue: var bool) =
  ## strips leading stop words and titles ("The", "Chancellor", "U.S. President") and trailing stop words
  template toks: untyped = context.toks
  while a < b and (toks[a].lower in stopWords or (not keepAdjectives and toks[a].lower in nonEntity)) and
        not toks[a].acro and not isTitleToken(toks[a].lower) and not newPlace(toks, a, b): inc a
  var lastTitle = -1
  for k in a ..< min(b, a + 4):
    if isTitleToken(toks[k].lower) and not toks[k].acro: lastTitle = k
  if lastTitle >= 0 and toks[b - 1].lower notin orgWords:   # "Premier League" is no title + name
    a = lastTitle + 1
    titleCue = true
  while b > a and (toks[b - 1].lower in stopWords or toks[b - 1].lower in nonEntity) and not toks[b - 1].acro: dec b

proc setKnown(occ: var Occ, name0: string, k: EntityType, nm: string): RunKind =
  occ.kind = k
  occ.name = nm
  if occ.alias.len == 0 and nm != name0: occ.alias = name0
  crOcc

proc classifySingle(token: Tok, titleCue, legal: bool, kind: var EntityType): RunKind =
  ## one capitalised token: crOcc with `kind` set, crSingle (a person's surname candidate) or crNone
  if token.acro:
    if token.s in genericAcronyms or token.s.anyIt(it.isDigit): return crNone
    kind = etOrg
    return crOcc
  if looksTech(token.lower):
    kind = etTech
    return crOcc
  if isLawCompound(token.lower):
    kind = etLaw
    return crOcc
  if titleCue and isPlainName(token):                          # "President Putin"
    kind = etPerson
    return crOcc
  if (token.mixed and token.cap and token.lower notin legalForms) or (legal and token.cap):
    kind = etOrg
    return crOcc
  if token.cap and isPlainName(token) and token.s.len >= 3: return crSingle
  crNone

proc classifyMulti(context: Ctx, a, b: int, name0: string, titleCue, legal: bool, sentence: int,
                   occ: var Occ): RunKind =
  ## a run of several tokens: law, organisation, place or person by its words, else a guess
  template toks: untyped = context.toks
  let n = b - a
  var allCapsRun = true
  for k in a ..< b:
    if not (toks[k].acro or toks[k].num or toks[k].lower in connectors): allCapsRun = false
  if allCapsRun: return crNone                                   # "FIRST ON FOX": a banner, not a name
  var lows: seq[string]
  for k in a ..< b: lows.add toks[k].lower
  for w in lows:
    if w in lawWords and (w == lows[^1] or isLawCompound(w)) and lows.len >= 2: return occ.setKnown(name0, etLaw, name0)
  if lows[^1] in orgWords or lows[0] in orgFirst or legal: return occ.setKnown(name0, etOrg, name0)
  if lows[^1] in locWords: return occ.setKnown(name0, etLoc, name0)
  var plain = true
  for k in a ..< b:
    if not (isPlainName(toks[k]) or isConnector(toks[k]) or toks[k].s.len == 1): plain = false
  if plain and n <= 4:
    if titleCue or lows[0] in firstNames or context.speechNear(a, b):
      return occ.setKnown(name0, etPerson, name0)
  if context.titleCase.contains(sentence) or n > 4: return crNone
  occ.guess = true
  # two or three plain capitalised words in English text are mostly a person ("Chris Sale")
  if plain and n <= 3 and context.lang == lEn: return occ.setKnown(name0, etPerson, name0)
  occ.setKnown(name0, etOrg, name0)

proc classifyRun(context: Ctx, a0, b0: int, field: int, occ: var Occ, keepAdjectives: bool): RunKind =
  ## Classifies the capitalised run toks[a0 ..< b0]. With keepAdjectives, a leading "German"/"Europäische" stays
  ## part of the name (so that "European Commission" and "Deutsche Bahn" are found).
  var a = a0
  var b = b0
  template toks: untyped = context.toks
  var titleCue = false
  if b0 - a0 >= 2:                                   # "New York": a listed name wins over stop-word trimming
    let full = joinToks(toks, a0, b0)
    let (listed, h) = lookupAlias(full, false)
    if listed:
      occ = Occ(name: h.name, alias: (if full != h.name: full else: ""), kind: h.kind, sent: toks[a0].sent,
                lo: toks[a0].lo, hi: toks[b0 - 1].hi, field: field)
      return crOcc
  trimRun(context, a, b, keepAdjectives, titleCue)
  if a >= b: return crNone
  let sentence = toks[a].sent
  var legal = false
  let surfaceFull = joinToks(toks, a, b)
  while b - a > 1 and toks[b - 1].lower in legalForms:
    legal = true
    dec b
  let n = b - a
  if n > MaxRunTokens: return crNone
  let name0 = joinToks(toks, a, b)
  let allCaps = n == 1 and toks[a].acro
  occ = Occ(name: name0, alias: (if surfaceFull != name0: surfaceFull else: ""), sent: sentence,
            lo: toks[a].lo, hi: toks[b - 1].hi, field: field)
  let (hit, h) = lookupAlias(name0, allCaps)
  if hit: return occ.setKnown(name0, h.kind, h.name)
  if n == 1:
    var kind: EntityType
    result = classifySingle(toks[a], titleCue, legal, kind)
    if result == crOcc: result = occ.setKnown(name0, kind, toks[a].s)
    return
  classifyMulti(context, a, b, name0, titleCue, legal, sentence, occ)

proc classify(context: Ctx, a, b: int, field: int, occ: var Occ): RunKind =
  result = classifyRun(context, a, b, field, occ, true)
  if result != crOcc or occ.guess:
    result = classifyRun(context, a, b, field, occ, false)

# ---- article level --------------------------------------------------------------------------------------------

proc detectLang(toks: seq[Tok]): Lang =
  var de, en = 0
  for token in toks:
    if token.lower in deMarkers: inc de
    if token.lower in enMarkers: inc en
  if de > en: lDe else: lEn

proc findSentenceRanges(toks: seq[Tok]): seq[(int, int, int)] =
  ## (first token, end token, sentence index)
  var a = 0
  while a < toks.len:
    var b = a
    while b < toks.len and toks[b].sent == toks[a].sent: inc b
    result.add (a, b, toks[a].sent)
    a = b

proc isTitleCaseSentence(toks: seq[Tok], a, b: int): bool =
  var words, caps = 0
  for k in a ..< b:
    let token = toks[k]
    if token.num or token.lower in connectors or (token.lower in stopWords and token.lower.len <= 4) or token.lower == "&": continue
    inc words
    if token.cap or token.acro: inc caps
  words >= 5 and caps * 10 >= words * 8

proc relWeight(title: bool, verb: bool): float32 =
  if verb: (if title: 1.5'f32 else: 1.0'f32)
  else: (if title: 1.0'f32 else: 0.6'f32)

proc stripGenitives(toks: var seq[Tok]) =
  ## German genitive "Trumps Politik": a capitalised word ending in "s" whose stem is a known name or appears
  ## on its own in the same article is the stem (marked `poss`, so it ends a multi-word name).
  var stems = initHashSet[string]()
  for token in toks:
    if token.cap and not token.acro and not token.num and not token.s.endsWith("s"): stems.incl token.lower
  for token in toks.mitems:
    if not token.cap or token.acro or token.num or token.mixed or token.s.len < 4 or token.s[^1] != 's' or token.s.find({'-', '.', ' '}) >= 0: continue
    let stem = token.lower[0 ..< token.lower.len - 1]
    if lookupAlias(token.s, false)[0]: continue                       # "Paris", "Texas": already a name
    if stem in stems or lookupAlias(token.s[0 ..< token.s.len - 1], false)[0]:
      token.s.setLen(token.s.len - 1)
      token.lower = stem
      token.hi -= 1
      token.poss = true

const
  TickerFactor* = 0.25'f32     ## the weight a relation keeps in a news ticker / live blog / digest (tickerFactor)
  TickerMinEntities = 12       ## an article naming this many entities is a digest, whatever its title says
  TickerStarts = ["news:", "news -", "news –", "liveblog", "live-blog", "newsblog", "live:", "liveticker", "live-ticker",
                  "newsticker", "ticker:", "live updates", "morning briefing", "evening briefing", "die lage",
                  "nachrichten kompakt", "news kompakt", "the latest:", "today's headlines", "kurz und knapp"]
  TickerParts = [" - live", " – live", " — live", "(live)", "live updates", "as it happened", "liveblog",
                 "newsblog", "liveticker", "live-ticker", "newsticker", "im liveblog", "im ticker", "der überblick",
                 "news des tages", "nachrichten des tages", "what we know so far"]

proc tickerFactor*(title: string, entities: int): float32 =
  ## A news ticker, live blog or digest names many unrelated things side by side ("News: Ukraine talks, US President
  ## Trump, AfD data leak"): its relations count TickerFactor instead of fully. 1 for an ordinary article.
  let token = title.toLowerAscii.strip
  if entities >= TickerMinEntities: return TickerFactor
  for prefix in TickerStarts:
    if token.startsWith(prefix): return TickerFactor
  for prefix in TickerParts:
    if prefix in token: return TickerFactor
  1'f32

proc findOccurrences(context: Ctx, ranges: seq[(int, int, int)], titleToks: int,
                     occs: var seq[Occ], singles: var seq[(int, int)]) =
  ## the capitalised runs of every sentence; `singles` are one-token runs (token index, field) resolved later
  for (a, b, s) in ranges:
    let field = if a < titleToks: 0 else: 1
    var k = a
    while k < b:
      if not capish(context.toks[k]) or context.toks[k].num:
        inc k
        continue
      var e = k + 1
      while e < b and not context.toks[e - 1].poss:
        if capish(context.toks[e]) and context.toks[e].gapOk and not context.toks[e].num: inc e
        elif e + 1 < b and isConnector(context.toks[e]) and context.toks[e].gapOk and capish(context.toks[e + 1]) and context.toks[e + 1].gapOk and
             context.particleBridges(k, e):
          e += 2
        elif e + 2 < b and isConnector(context.toks[e]) and isConnector(context.toks[e + 1]) and capish(context.toks[e + 2]) and
             context.toks[e].gapOk and context.toks[e + 1].gapOk and context.toks[e + 2].gapOk and context.particleBridges(k, e):
          e += 3
        else: break
      # "Apple CEO Tim Cook": a known name in front of a title is its own run
      var start = k
      for p in k + 1 ..< e:
        if isTitleToken(context.toks[p].lower) and not context.toks[p].acro:
          var pre: Occ
          if context.classify(k, p, field, pre) == crOcc and not pre.guess:
            occs.add pre
            start = p
          break
      var occurrence: Occ
      case context.classify(start, e, field, occurrence)
      of crOcc: occs.add occurrence
      of crSingle:
        for q in start ..< e:               # classify() trimmed the run down to one token: find it
          if context.toks[q].lo == occurrence.lo:
            singles.add (q, field)
            break
      of crNone: discard
      k = e


proc resolveLoneNames(context: Ctx, occs: var seq[Occ], singles: seq[(int, int)]) =
  # lone names: surname of a person / first word of an organisation of this article
  var surnames = initTable[string, string]()
  var firsts = initTable[string, (string, EntityType)]()
  for occurrence in occs:
    let parts = occurrence.name.split(' ')
    if parts.len >= 2 and not occurrence.guess:
      if occurrence.kind == etPerson: surnames[unicode.toLower(parts[^1])] = occurrence.name
      elif occurrence.kind == etOrg: firsts[unicode.toLower(parts[0])] = (occurrence.name, occurrence.kind)
  for (q, field) in singles:
    let token = context.toks[q]
    var occurrence = Occ(name: token.s, sent: token.sent, lo: token.lo, hi: token.hi, field: field)
    if token.lower in surnames:
      occurrence.name = surnames[token.lower]; occurrence.kind = etPerson; occurrence.alias = token.s
    elif token.lower in firsts:
      occurrence.name = firsts[token.lower][0]; occurrence.kind = firsts[token.lower][1]; occurrence.alias = token.s
    elif context.lang == lEn and not token.sentStart and not context.titleCase.contains(token.sent):
      occurrence.guess = true
      occurrence.kind = if context.speechNear(q, q + 1): etPerson else: etOrg
    else: continue
    occs.add occurrence
  # a titled lone surname ("President Putin") joins the full name found elsewhere
  for occurrence in occs.mitems:
    if occurrence.kind == etPerson and ' ' notin occurrence.name:
      let lowered = unicode.toLower(occurrence.name)
      if lowered in surnames:
        occurrence.alias = occurrence.name
        occurrence.name = surnames[lowered]
  occs.sort(proc(x, y: Occ): int = (if x.field != y.field: cmp(x.field, y.field) else: cmp(x.lo, y.lo)))


proc dropWeakGuesses(context: Ctx, occs: var seq[Occ]) =
  # guesses in German text need a second mention (or the headline)
  var count = initCountTable[string]()
  for occurrence in occs: count.inc occurrence.name
  var kept: seq[Occ]
  for occurrence in occs:
    if occurrence.name.len < 2 or occurrence.name.len > 60: continue
    if occurrence.guess and context.lang == lDe and count[occurrence.name] < 2 and occurrence.field != 0: continue
    kept.add occurrence
  occs = kept


proc rankMentions(occs: seq[Occ]): seq[Mention] =
  ## one mention per entity, best first
  # headline first, then most frequent, then first seen
  var byName = initOrderedTable[string, Mention]()
  var occCount = initCountTable[string]()
  for occurrence in occs:
    occCount.inc occurrence.name
    if occurrence.name notin byName:
      byName[occurrence.name] = Mention(name: occurrence.name, alias: occurrence.alias, kind: occurrence.kind, sentence: occurrence.sent, inTitle: occurrence.field == 0,
                            guess: occurrence.guess)
    elif occurrence.field == 0: byName[occurrence.name].inTitle = true
  var ments: seq[Mention]
  for mention in byName.values: ments.add mention
  ments.sort(proc(x, y: Mention): int =
    if x.inTitle != y.inTitle: return cmp(int(y.inTitle), int(x.inTitle))
    cmp(occCount[y.name], occCount[x.name]))
  if ments.len > MaxEntities: ments.setLen(MaxEntities)
  ments


proc buildRelations(occs: seq[Occ], ments: seq[Mention], fields: array[2, string]): seq[Relation] =
  ## pairs inside one sentence (verb triggers decide the kind), plus a faint link between the main entities
  var keep = initHashSet[string]()
  for mention in ments: keep.incl mention.name
  type Key = (string, string, RelKind)
  var rels = initTable[Key, float32]()
  var verbPairs = initHashSet[(string, string)]()
  proc put(a, b: string, kind: RelKind, w: float32) =
    var x = a
    var y = b
    if kind == rkCo and x > y: swap(x, y)
    let key = (x, y, kind)
    if rels.getOrDefault(key, 0) < w: rels[key] = w
  var q = 0
  while q < occs.len:
    var e = q
    while e < occs.len and occs[e].sent == occs[q].sent: inc e
    let group = occs[q ..< e]
    q = e
    if group.len < 2: continue
    let inTitle = group[0].field == 0
    for i in 0 ..< group.len:
      let last = if group.len > 8: min(group.len - 1, i + 1) else: group.len - 1
      for j in i + 1 .. last:
        let x = group[i]
        let y = group[j]
        if x.name == y.name or x.name notin keep or y.name notin keep: continue
        var between = ""
        if y.lo > x.hi and y.lo - x.hi <= 100: between = unicode.toLower(fields[x.field][x.hi ..< y.lo])
        # a verb links the two entities on either side of it, never a pair with another entity in between
        let (isRel, kind) = if j == i + 1: relationOf(between) else: (false, rkCo)
        if isRel:
          var src = x.name
          var dst = y.name
          if kind != rkCoop and (" by " in between or "wird von" in between): swap(src, dst)
          put(src, dst, kind, relWeight(inTitle, true))
          verbPairs.incl (min(x.name, y.name), max(x.name, y.name))
        else:
          put(x.name, y.name, rkCo, relWeight(inTitle, false))
  for i in 0 ..< min(ments.len, 6):
    for j in i + 1 ..< min(ments.len, 6):
      put(ments[i].name, ments[j].name, rkCo, 0.2)
  for key, w in rels:
    if key[2] == rkCo and (min(key[0], key[1]), max(key[0], key[1])) in verbPairs: continue
    result.add Relation(a: key[0], b: key[1], kind: key[2], weight: w)
  result.sort(proc(x, y: Relation): int = cmp((x.a, x.b, int(x.kind)), (y.a, y.b, int(y.kind))))

proc extract*(title, text: string): Extracted =
  ## Entities and relations of one article (`title` is weighted higher than `text`).
  var body = text
  if body.len > MaxBodyBytes:
    var cut = MaxBodyBytes
    while cut > 0 and (ord(body[cut]) and 0xC0) == 0x80: dec cut
    body.setLen(cut)
  var context = Ctx(titleCase: initHashSet[int](), titleSents: initHashSet[int]())
  let titleEnd = tokenize(title, 0, context.toks)
  let titleToks = context.toks.len
  discard tokenize(body, titleEnd, context.toks)
  for k in 0 ..< titleToks: context.titleSents.incl context.toks[k].sent
  stripGenitives(context.toks)
  context.lang = detectLang(context.toks)
  let ranges = findSentenceRanges(context.toks)
  for (a, b, s) in ranges:
    if isTitleCaseSentence(context.toks, a, b): context.titleCase.incl s
  var occs: seq[Occ]
  var singles: seq[(int, int)]                 # token index, field
  context.findOccurrences(ranges, titleToks, occs, singles)
  context.resolveLoneNames(occs, singles)
  context.dropWeakGuesses(occs)
  result.mentions = rankMentions(occs)
  result.relations = buildRelations(occs, result.mentions, [title, body])
