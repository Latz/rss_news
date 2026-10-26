## Stage 3: the deterministic gist. An abstract becomes at most three sentences, in reading order:
## the Problem, the Method and the Result. No model, no network: sentences are split abbreviation-safe and each
## is scored per role by cue phrases plus where it stands in the abstract.
import std/[algorithm, sequtils, strutils]

const
  MaxSentenceChars* = 240
  Abbreviations = ["al", "fig", "figs", "eq", "eqs", "vs", "cf", "approx", "dr", "prof", "mr", "mrs", "ms", "no",
                   "sec", "secs", "ref", "refs", "ca", "resp", "incl", "inc", "ltd", "co", "st", "vol", "pp",
                   "eds", "ed", "est", "viz", "e.g", "i.e", "etc.", "ph.d", "u.s", "u.k", "a.m", "p.m",
                   # German
                   "bzw", "usw", "vgl", "ggf", "abb", "tab", "bspw", "sog", "evtl", "inkl", "zzgl", "bzgl", "kap",
                   "nr", "hrsg"]
  GermanMonths = ["januar", "februar", "märz", "april", "mai", "juni", "juli", "august", "september", "oktober",
                  "november", "dezember"]

  ProblemCues = ["however", "challenge", "problem", "remains", "remain ", "limited", "lack", "despite", "bottleneck",
                 "difficult", "hard to", "unclear", "fail", "suffer", "growing", "increasingly", "critical",
                 "vulnerab", "costly", "expensive", "open question", "little is known", "important", "needed",
                 # German
                 "jedoch", "allerdings", "herausforderung", "fehlt", "mangel", "begrenzt", "trotz", "schwierig",
                 "unklar", "zunehmend", "kritisch", "aufwendig", "teuer", "offene frage", "bisher kaum", "nach wie vor"]
  MethodCues = ["we propose", "we present", "we introduce", "we develop", "we design", "we describe", "we study",
                "we implement", "we build", "this paper", "this work", "this article", "novel", "approach",
                "framework", "technique", "algorithm", "method", "based on", "we use", "we combine", "we extend",
                "we formalize", "we show how", "tool",
                # German
                "wir stellen", "wir präsentieren", "wir entwickeln", "wir schlagen", "wir untersuchen", "wir zeigen, wie",
                "wir beschreiben", "wir verwenden", "wir implementieren", "dieser beitrag", "diese arbeit",
                "dieser artikel", "neuartig", "ansatz", "verfahren", "methode", "basierend auf", "auf basis"]
  ResultCues = ["result", "we show", "show that", "shows that", "demonstrate", "achieve", "outperform", "improve",
                "reduce", "evaluat", "experiment", "found that", "find that", "faster", "speedup", "accuracy",
                "compared to", "compared with", "state-of-the-art", "benchmark", "in practice", "orders of magnitude",
                "%",
                # German
                "ergebnis", "wir zeigen", "zeigt, dass", "zeigen, dass", "erreicht", "erzielt", "verbessert",
                "reduziert", "evaluation", "experiment", "schneller", "genauigkeit", "im vergleich", "übertrifft"]

type Role = enum rProblem, rMethod, rResult


func decodeEntities(text: string): string =
  result = text
  for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                 ("&amp;", "&")]:
    result = result.replace(a, b)

func stripTags(text: string): string =
  var inTag = false
  for character in text:
    if character == '<': inTag = true; result.add ' '
    elif character == '>' and inTag: inTag = false
    elif not inTag: result.add character

func cleanAbstract*(raw: string): string =
  ## Markup, entities, feed boilerplate ("arXiv:2410.01234v1 Announce Type: new Abstract: ...") and runs of
  ## whitespace removed.
  var text = decodeEntities(stripTags(raw)).splitWhitespace.join(" ")
  let marker = text.find("Abstract:")
  if marker in 0 .. 120 and (text.startsWith("arXiv:") or text.contains("Announce Type")):
    text = text[marker + "Abstract:".len .. ^1].strip
  elif text.startsWith("Abstract:") or text.startsWith("Abstract."):
    text = text[9 .. ^1].strip
  text

func tokenBefore(text: string, dot: int): string =
  ## The word that ends at the period at `dot` (inner periods kept: "e.g", "U.S").
  var start = dot - 1
  while start >= 0 and text[start] notin {' ', '\t', '(', '[', '"', '\''}: dec start
  result = text[start + 1 ..< dot].toLowerAscii

func isInitialism(tok: string): bool =
  ## "J" in "J. Smith", "e.g", "U.S", "Ph.D": not a sentence end.
  if tok.len == 1 and tok[0].isAlphaAscii: return true
  if '.' in tok:
    for part in tok.split('.'):
      if part.len > 2: return false
    return true

func startsSentence(character: char): bool = character.isUpperAscii or character.isDigit or character in {'"', '\'', '(', '['}

func splitSentences*(text: string): seq[string] =
  ## Splits at . ! ? followed by white space and a capital, a digit or an opening quote, except after a known
  ## abbreviation, an initial or an initialism.
  var start = 0
  var i = 0
  while i < text.len:
    let character = text[i]
    if character in {'.', '!', '?'}:
      var sentenceEnd = i + 1
      while sentenceEnd < text.len and text[sentenceEnd] in {'"', '\'', ')', ']'}: inc sentenceEnd
      var nxt = sentenceEnd
      while nxt < text.len and text[nxt] in {' ', '\t'}: inc nxt
      let spaced = nxt > sentenceEnd
      var split = sentenceEnd >= text.len or (spaced and startsSentence(text[nxt]))
      if split and character == '.':
        let tok = tokenBefore(text, i)
        if tok in Abbreviations or isInitialism(tok): split = false
        elif tok.len in 1 .. 2 and tok.allCharsInSet({'0' .. '9'}) and spaced:
          # German ordinal date: "am 3. Mai 2024" is not a sentence end
          var w = nxt
          while w < text.len and (text[w].isAlphaAscii or text[w].ord >= 128): inc w
          if text[nxt ..< w].toLowerAscii in GermanMonths: split = false
      if split:
        let cleaned = text[start ..< sentenceEnd].strip
        if cleaned.len > 0: result.add cleaned
        start = nxt
        i = nxt
        continue
      i = sentenceEnd
      continue
    inc i
  if start < text.len:
    let cleaned = text[start .. ^1].strip
    if cleaned.len > 0: result.add cleaned

func cueScore(low: string, cues: openArray[string]): float =
  for character in cues:
    if character in low: result += 1.0

func roleScore(role: Role, low: string, idx, n: int): float =
  let pos = if n > 1: idx.float / (n - 1).float else: 0.0   # 0 = first sentence, 1 = last
  case role
  of rProblem:
    result = cueScore(low, ProblemCues) * 1.2 + (1.0 - pos) * 1.5
    result -= cueScore(low, MethodCues) * 0.4          # "we propose" is the method, not the problem
  of rMethod:
    result = cueScore(low, MethodCues) * 1.4 + (1.0 - abs(pos - 0.45) * 1.5) * 0.5
  of rResult:
    result = cueScore(low, ResultCues) * 1.2 + pos * 1.5
    for ch in low:
      if ch.isDigit: result += 0.35; break
  if low.len < 40: result -= 1.5                         # fragments make bad gists
  elif low.len > 400: result -= 0.5

func shorten(text: string): string =
  if text.len <= MaxSentenceChars: return text
  var cut = MaxSentenceChars - 1
  while cut > MaxSentenceChars div 2 and text[cut] != ' ': dec cut
  text[0 ..< cut].strip(chars = {' ', ',', ';', ':'}) & "…"

func gist*(abstractRaw: string): seq[string] =
  ## Up to three sentences in reading order: Problem, Method and Result of the abstract (fewer if it is shorter).
  let sents = splitSentences(cleanAbstract(abstractRaw))
  if sents.len <= 3:
    for text in sents: result.add shorten(text)
    return
  let lows = sents.mapIt(it.toLowerAscii)
  var taken: seq[int]
  # the result is the most valuable sentence, then the method; the problem takes what is left
  for role in [rResult, rMethod, rProblem]:
    var best = -1
    var bestScore = -1e9
    for i in 0 ..< sents.len:
      if i in taken: continue
      let score = roleScore(role, lows[i], i, sents.len)
      if score > bestScore: bestScore = score; best = i
    taken.add best
  taken.sort()
  for i in taken: result.add shorten(sents[i])
