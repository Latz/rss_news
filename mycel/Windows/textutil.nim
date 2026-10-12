## Textwerkzeuge fuer die UI: Zusammenfassung, Suchbegriffe, Zeitstempel. Rein.
import std/[strutils, times, unicode]

const Abbreviations = ["z", "b", "d", "h", "u", "a", "ca", "dr", "nr", "prof",
  "bzw", "usw", "etc", "vgl", "ggf", "sog", "evtl", "inkl", "tel", "str", "st",
  "mrd", "mio", "ggü", "nr", "abs", "jh", "us", "hr", "fr"]

func isAbbreviation(word: string): bool =
  let w = word.toLowerAscii.strip(chars = {'.', '(', '"'})
  w.len <= 1 or w in Abbreviations

func firstSentences*(text: string, n: int): string =
  ## Die ersten `n` Saetze (einfache extraktive Zusammenfassung). Ein Satz endet
  ## an . ! ? gefolgt von Leerraum und einem Grossbuchstaben/einer Ziffer/einem
  ## Anfuehrungszeichen; gaengige Abkuerzungen ("z. B.", "Dr.") trennen nicht.
  let s = text.strip()
  var count = 0
  var wordStart = 0
  var i = 0
  while i < s.len:
    let c = s[i]
    if c in {' ', '\t', '\n'}: wordStart = i + 1
    if c in {'.', '!', '?'}:
      var j = i + 1
      while j < s.len and s[j] in {'"', '\'', ')'}: inc j  # schliessende Zeichen
      let atEnd = j >= s.len
      if atEnd or s[j] in {' ', '\n'}:
        var k = j
        while k < s.len and s[k] in {' ', '\n'}: inc k
        let startsSentence = k >= s.len or s[k].isUpperAscii or s[k] in Digits or
          s[k] in {'"', '\''} or ord(s[k]) >= 0x80
        let abbr = c == '.' and isAbbreviation(s[wordStart ..< i])
        if startsSentence and not abbr:
          inc count
          if count >= n or atEnd: return s[0 ..< j]
          i = k - 1
          wordStart = k
    inc i
  s

func queryTokens*(query: string): seq[string] =
  ## Kleingeschriebene Suchbegriffe (durch Leerraum getrennt).
  for t in strutils.splitWhitespace(query.toLower):
    if t.len > 0: result.add t

func matchesQuery*(haystackLower: string, tokens: seq[string]): bool =
  ## Alle Begriffe muessen als Teilstring vorkommen (UND-Verknuepfung);
  ## `haystackLower` muss bereits kleingeschrieben sein. Leere Suche trifft nichts.
  if tokens.len == 0: return false
  for t in tokens:
    if t notin haystackLower: return false
  true

func truncateChars*(s: string, maxChars: int): string =
  ## Kuerzt auf `maxChars` Zeichen (Unicode-sicher) und haengt "..." an.
  if s.runeLen <= maxChars: return s
  var count = 0
  var cut = 0
  for r in s.runes:
    if count >= maxChars: break
    cut += r.size
    inc count
  s[0 ..< cut] & "..."

proc formatStamp*(unix: int64, useUtc = false): string =
  ## "dd.MM. HH:mm" in lokaler Zeit (bzw. UTC fuer Tests).
  let t = fromUnix(unix)
  (if useUtc: t.utc else: t.local).format("dd.MM. HH:mm")

func hostOf*(url: string): string =
  ## Hostname einer URL ("https://www.heise.de/rss" -> "heise.de").
  var s = url
  let p = s.find("://")
  if p >= 0: s = s[p + 3 .. ^1]
  let e = s.find({'/', '?', '#'})
  if e >= 0: s = s[0 ..< e]
  if s.startsWith("www."): s = s[4 .. ^1]
  s
