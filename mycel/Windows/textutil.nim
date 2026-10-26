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
  let input = text.strip()
  var count = 0
  var wordStart = 0
  var i = 0
  while i < input.len:
    let character = input[i]
    if character in {' ', '\t', '\n'}: wordStart = i + 1
    if character in {'.', '!', '?'}:
      var j = i + 1
      while j < input.len and input[j] in {'"', '\'', ')'}: inc j  # schliessende Zeichen
      let atEnd = j >= input.len
      if atEnd or input[j] in {' ', '\n'}:
        var k = j
        while k < input.len and input[k] in {' ', '\n'}: inc k
        let startsSentence = k >= input.len or input[k].isUpperAscii or input[k] in Digits or
          input[k] in {'"', '\''} or ord(input[k]) >= 0x80
        let abbr = character == '.' and isAbbreviation(input[wordStart ..< i])
        if startsSentence and not abbr:
          inc count
          if count >= n or atEnd: return input[0 ..< j]
          i = k - 1
          wordStart = k
    inc i
  input

func queryTokens*(query: string): seq[string] =
  ## Kleingeschriebene Suchbegriffe (durch Leerraum getrennt).
  for token in strutils.splitWhitespace(query.toLower):
    if token.len > 0: result.add token

func matchesQuery*(haystackLower: string, tokens: seq[string]): bool =
  ## Alle Begriffe muessen als Teilstring vorkommen (UND-Verknuepfung);
  ## `haystackLower` muss bereits kleingeschrieben sein. Leere Suche trifft nichts.
  if tokens.len == 0: return false
  for token in tokens:
    if token notin haystackLower: return false
  true

func truncateChars*(text: string, maxChars: int): string =
  ## Kuerzt auf `maxChars` Zeichen (Unicode-sicher) und haengt "..." an.
  if text.runeLen <= maxChars: return text
  var count = 0
  var cut = 0
  for rune in text.runes:
    if count >= maxChars: break
    cut += rune.size
    inc count
  text[0 ..< cut] & "..."

proc formatStamp*(unix: int64, useUtc = false): string =
  ## "dd.MM. HH:mm" in lokaler Zeit (bzw. UTC fuer Tests).
  let time = fromUnix(unix)
  (if useUtc: time.utc else: time.local).format("dd.MM. HH:mm")

func hostOf*(url: string): string =
  ## Hostname einer URL ("https://www.heise.de/rss" -> "heise.de").
  var text = url
  let schemeEnd = text.find("://")
  if schemeEnd >= 0: text = text[schemeEnd + 3 .. ^1]
  let pathStart = text.find({'/', '?', '#'})
  if pathStart >= 0: text = text[0 ..< pathStart]
  if text.startsWith("www."): text = text[4 .. ^1]
  text
