## TF-IDF-Vektoren und Kosinus-Aehnlichkeit. Rein (keine IO), deterministisch.
##
## Terme werden per FNV-1a auf 32-Bit-IDs gehasht; Vektoren sind duenn besetzt,
## nach ID sortiert und L2-normalisiert, sodass der Kosinus ein Skalarprodukt ist.
import std/[algorithm, math, sets, strutils, tables, unicode]

type
  SparseVec* = seq[tuple[id: uint32, w: float32]]

  Idf* = object
    ## Dokumentfrequenzen eines Korpus.
    docCount*: int
    df: Table[uint32, int]

const
  MinTokenLen = 3
  GramLen = 4                   ## Laenge der Zeichen-N-Gramme
  GramFlag* = 0x80000000'u32    ## Hochbit in der Term-ID: Zeichen-N-Gramm (sonst Wort)
  StopWords = ["aber", "alle", "allem", "allen", "aller", "alles", "als", "also",
    "auch", "auf", "aus", "bei", "beim", "bereits", "bin", "bis", "bist", "dabei",
    "dafür", "dagegen", "daher", "damit", "dann", "das", "dass", "dazu", "dein",
    "dem", "den", "denn", "der", "des", "dessen", "die", "dies", "diese",
    "diesem", "diesen", "dieser", "dieses", "doch", "dort", "durch", "ein",
    "eine", "einem", "einen", "einer", "eines", "einige", "er", "es", "etwa",
    "euch", "für", "gegen", "gibt", "habe", "haben", "hat", "hatte", "hatten",
    "hier", "hin", "hinter", "ich", "ihm", "ihn", "ihr", "ihre", "ihrem", "ihren",
    "ihrer", "im", "immer", "in", "ins", "ist", "ja", "jede", "jedem", "jeden",
    "jeder", "jedes", "jetzt", "kann", "kein", "keine", "können", "man", "mehr",
    "mit", "muss", "müssen", "nach", "nicht", "noch", "nun", "nur", "ob", "oder",
    "ohne", "sagt", "schon", "sei", "sein", "seine", "seinem", "seinen", "seiner",
    "sich", "sie", "sind", "so", "sollen", "soll", "sowie", "über", "um", "und",
    "uns", "unter", "vom", "von", "vor", "war", "waren", "wann", "warum", "was",
    "weil", "weiter", "welche", "wenn", "wer", "werden", "wie", "wieder", "wir",
    "wird", "wo", "wurde", "wurden", "zu", "zum", "zur", "zwischen", "mehr",
    "neue", "neuen", "neuer", "neues", "gut", "viele", "vielen", "rund", "laut",
    "heute", "gestern", "morgen", "the", "and", "for", "with",
    # Redaktions-Fuellwoerter und Sendungsnamen: verbinden Unzusammengehoeriges
    "tagesschau", "tagesthemen", "uhr", "sekunden", "minuten", "liveblog", "video",
    "bilder", "fotos", "kommentar", "analyse", "interview", "newsblog", "podcast",
    "ticker", "livestream", "meinung", "gastbeitrag", "nachrichten", "newsletter"]

  Suffixes = ["heiten", "keiten", "lichen", "licher", "liches", "ungen", "ischen",
    "ischer", "isches", "heit", "keit", "liche", "lich", "ung", "ische", "isch",
    "ern", "er", "en", "es", "em", "e", "n", "s"]  # laengste zuerst
  MinStemLen = 4

let stopSet = StopWords.toHashSet  ## nur gelesen, daher auch aus Worker-Threads nutzbar

proc isStopWord(w: string): bool =
  {.cast(gcsafe).}:
    w in stopSet

func isNoiseNumber(w: string): bool =
  ## Reine Zahlen ohne Aussagekraft: Uhrzeiten und Datumsteile (1-2 Ziffern) sowie
  ## Jahreszahlen (1900-2100) verbinden Unzusammengehoeriges.
  if w.len == 0 or not w.allCharsInSet({'0' .. '9'}): return false
  if w.len <= 2: return true
  w.len == 4 and w >= "1900" and w <= "2100"

func fold*(w: string): string =
  ## Umlaute und ss falten (a/o/u, ss), damit Schreibvarianten gleich werden.
  for r in w.runes:
    case r.int
    of 0xE4: result.add "a"
    of 0xF6: result.add "o"
    of 0xFC: result.add "u"
    of 0xDF: result.add "ss"
    else: result.add r.toUTF8

func stem*(word: string): string =
  ## Leichter deutscher Wortstamm: Umlautfaltung und Entfernen der laengsten
  ## passenden Flexions-/Ableitungsendung (Mindeststamm 4 Zeichen). Bewusst einfach:
  ## "Hinrichtung/Hinrichtungen", "Bundestag/Bundestages", "Rakete/Raketen" werden gleich.
  let s = fold(word.toLower)
  var cut = 0
  for suf in Suffixes:
    if suf.len > cut and s.endsWith(suf) and s.len - suf.len >= MinStemLen:
      cut = suf.len
  s[0 ..< s.len - cut]

proc tokenize*(text: string): seq[string] =
  ## Zerlegt Text in kleingeschriebene Terme (Buchstaben/Ziffern), ohne
  ## deutsche Stoppwoerter; zweibuchstabige Akronyme (EU, KI, US) bleiben erhalten.
  var word = ""
  var runes = 0
  var allUpper = true
  proc flush(result: var seq[string], word: var string, runes: var int,
      allUpper: var bool) =
    if runes >= MinTokenLen or (runes == 2 and allUpper):
      let w = word.toLower
      if not isStopWord(w) and not isNoiseNumber(w): result.add stem(w)
    word.setLen(0)
    runes = 0
    allUpper = true
  for r in text.runes:
    if r.isAlpha or (r.int < 128 and char(r.int) in {'0' .. '9'}):
      word.add r.toUTF8
      inc runes
      if not r.isUpper: allUpper = false
    else:
      flush(result, word, runes, allUpper)
  flush(result, word, runes, allUpper)

proc charGrams*(text: string): seq[string] =
  ## Zeichen-4-Gramme der Woerter (Umlaute gefaltet, ohne Stoppwoerter und Rauschzahlen).
  ## Gramme bleiben innerhalb eines Wortes; kuerzere Woerter entfallen. Sie fangen
  ## Wortvarianten ab ("Lungenoperation" / "Operation an der Lunge"), die der
  ## leichte Stemmer nicht zusammenfuehrt.
  var word = ""
  proc flush(result: var seq[string], word: var string) =
    if word.len > 0:
      let w = word.toLower
      if not isStopWord(w) and not isNoiseNumber(w):
        let f = fold(w)
        for i in 0 .. f.len - GramLen: result.add f[i ..< i + GramLen]
    word.setLen(0)
  for r in text.runes:
    if r.isAlpha or (r.int < 128 and char(r.int) in {'0' .. '9'}): word.add r.toUTF8
    else: flush(result, word)
  flush(result, word)

func termId*(term: string): uint32 =
  ## FNV-1a-Hash eines Terms auf 31 Bit; das Hochbit bleibt frei fuer `GramFlag`.
  result = 2166136261'u32
  for c in term:
    result = (result xor c.uint32) * 16777619'u32
  result = result and not GramFlag

proc buildIdf*(docs: openArray[seq[string]]): Idf =
  ## Zaehlt fuer jeden Term, in wie vielen Dokumenten er vorkommt.
  result.docCount = docs.len
  for d in docs:
    var seen: seq[uint32]
    for t in d:
      let id = termId(t)
      if id notin seen: seen.add id
    for id in seen:
      result.df.mgetOrPut(id, 0) += 1

func idfWeight(idf: Idf, id: uint32): float32 =
  float32(ln((idf.docCount + 1).float / (idf.df.getOrDefault(id, 0) + 1).float) + 1.0)

proc vectorize*(tokens: seq[string], idf: Idf): SparseVec =
  ## TF-IDF-Vektor (sublinearer TF, geglaettetes IDF), L2-normalisiert.
  var counts: Table[uint32, int]
  for t in tokens: counts.mgetOrPut(termId(t), 0) += 1
  var norm = 0.0'f32
  for id, c in counts:
    let w = float32(1.0 + ln(c.float)) * idf.idfWeight(id)
    result.add (id: id, w: w)
    norm += w * w
  result.sort(proc(a, b: tuple[id: uint32, w: float32]): int = cmp(a.id, b.id))
  if norm > 0:
    let inv = 1.0'f32 / sqrt(norm)
    for e in result.mitems: e.w *= inv

proc blend*(words, grams: SparseVec, wordShare: float32): SparseVec =
  ## Verschmilzt einen Wort- und einen Gramm-Vektor (beide normalisiert) zu einem
  ## Vektor, dessen Kosinus `wordShare * cosWorte + (1 - wordShare) * cosGramme` ist.
  ## Gramm-IDs tragen `GramFlag`, damit `similarityStats` nur Woerter als "gemeinsame
  ## Begriffe" zaehlt.
  let wa = sqrt(wordShare)
  let ga = sqrt(1.0'f32 - wordShare)
  # Woerter (Hochbit 0) sortieren vor Grammen (Hochbit 1): die Reihenfolge bleibt gueltig
  for e in words: result.add (id: e.id, w: e.w * wa)
  for e in grams: result.add (id: e.id or GramFlag, w: e.w * ga)

func cosine*(a, b: SparseVec): float32 =
  ## Kosinus-Aehnlichkeit zweier normalisierter Vektoren (0 .. 1).
  var i, j = 0
  while i < a.len and j < b.len:
    if a[i].id == b[j].id:
      result += a[i].w * b[j].w
      inc i
      inc j
    elif a[i].id < b[j].id: inc i
    else: inc j

proc toBlob*(v: SparseVec): string =
  ## Serialisiert als (id: uint32, w: float32)-Paare (little endian).
  result = newString(v.len * 8)
  for i, e in v:
    copyMem(addr result[i * 8], unsafeAddr e.id, 4)
    copyMem(addr result[i * 8 + 4], unsafeAddr e.w, 4)

proc fromBlob*(s: string): SparseVec =
  ## Gegenstueck zu `toBlob`.
  result.setLen(s.len div 8)
  for i in 0 ..< result.len:
    copyMem(addr result[i].id, unsafeAddr s[i * 8], 4)
    copyMem(addr result[i].w, unsafeAddr s[i * 8 + 4], 4)

func similarityStats*(a, b: SparseVec): tuple[sim: float32, shared: int, strongest: float32] =
  ## Kosinus plus Zahl gemeinsamer Terme und das staerkste gemeinsame Term-Gewicht
  ## (kleineres der beiden Gewichte): Grundlage fuer "mindestens zwei gemeinsame
  ## Begriffe" statt blosser Zufallsueberschneidung in einem Wort.
  var i, j = 0
  while i < a.len and j < b.len:
    if a[i].id == b[j].id:
      result.sim += a[i].w * b[j].w
      if (a[i].id and GramFlag) == 0:
        inc result.shared
        result.strongest = max(result.strongest, min(a[i].w, b[j].w))
      inc i
      inc j
    elif a[i].id < b[j].id: inc i
    else: inc j
