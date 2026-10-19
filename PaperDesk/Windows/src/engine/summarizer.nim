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


func decodeEntities(s: string): string =
  result = s
  for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                 ("&amp;", "&")]:
    result = result.replace(a, b)

func stripTags(s: string): string =
  var inTag = false
  for c in s:
    if c == '<': inTag = true; result.add ' '
    elif c == '>' and inTag: inTag = false
    elif not inTag: result.add c

func cleanAbstract*(raw: string): string =
  ## Markup, entities, feed boilerplate ("arXiv:2410.01234v1 Announce Type: new Abstract: ...") and runs of
  ## whitespace removed.
  var s = decodeEntities(stripTags(raw)).splitWhitespace.join(" ")
  let marker = s.find("Abstract:")
  if marker in 0 .. 120 and (s.startsWith("arXiv:") or s.contains("Announce Type")):
    s = s[marker + "Abstract:".len .. ^1].strip
  elif s.startsWith("Abstract:") or s.startsWith("Abstract."):
    s = s[9 .. ^1].strip
  s

func tokenBefore(text: string, dot: int): string =
  ## The word that ends at the period at `dot` (inner periods kept: "e.g", "U.S").
  var b = dot - 1
  while b >= 0 and text[b] notin {' ', '\t', '(', '[', '"', '\''}: dec b
  result = text[b + 1 ..< dot].toLowerAscii

func isInitialism(tok: string): bool =
  ## "J" in "J. Smith", "e.g", "U.S", "Ph.D": not a sentence end.
  if tok.len == 1 and tok[0].isAlphaAscii: return true
  if '.' in tok:
    for part in tok.split('.'):
      if part.len > 2: return false
    return true

func startsSentence(c: char): bool = c.isUpperAscii or c.isDigit or c in {'"', '\'', '(', '['}

func splitSentences*(text: string): seq[string] =
  ## Splits at . ! ? followed by white space and a capital, a digit or an opening quote, except after a known
  ## abbreviation, an initial or an initialism.
  var start = 0
  var i = 0
  while i < text.len:
    let c = text[i]
    if c in {'.', '!', '?'}:
      var e = i + 1
      while e < text.len and text[e] in {'"', '\'', ')', ']'}: inc e
      var nxt = e
      while nxt < text.len and text[nxt] in {' ', '\t'}: inc nxt
      let spaced = nxt > e
      var split = e >= text.len or (spaced and startsSentence(text[nxt]))
      if split and c == '.':
        let tok = tokenBefore(text, i)
        if tok in Abbreviations or isInitialism(tok): split = false
        elif tok.len in 1 .. 2 and tok.allCharsInSet({'0' .. '9'}) and spaced:
          # German ordinal date: "am 3. Mai 2024" is not a sentence end
          var w = nxt
          while w < text.len and (text[w].isAlphaAscii or text[w].ord >= 128): inc w
          if text[nxt ..< w].toLowerAscii in GermanMonths: split = false
      if split:
        let s = text[start ..< e].strip
        if s.len > 0: result.add s
        start = nxt
        i = nxt
        continue
      i = e
      continue
    inc i
  if start < text.len:
    let s = text[start .. ^1].strip
    if s.len > 0: result.add s

func cueScore(low: string, cues: openArray[string]): float =
  for c in cues:
    if c in low: result += 1.0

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

func shorten(s: string): string =
  if s.len <= MaxSentenceChars: return s
  var cut = MaxSentenceChars - 1
  while cut > MaxSentenceChars div 2 and s[cut] != ' ': dec cut
  s[0 ..< cut].strip(chars = {' ', ',', ';', ':'}) & "…"

func gist*(abstractRaw: string): seq[string] =
  ## Up to three sentences in reading order: Problem, Method and Result of the abstract (fewer if it is shorter).
  let sents = splitSentences(cleanAbstract(abstractRaw))
  if sents.len <= 3:
    for s in sents: result.add shorten(s)
    return
  let lows = sents.mapIt(it.toLowerAscii)
  var taken: seq[int]
  # the result is the most valuable sentence, then the method; the problem takes what is left
  for role in [rResult, rMethod, rProblem]:
    var best = -1
    var bestScore = -1e9
    for i in 0 ..< sents.len:
      if i in taken: continue
      let sc = roleScore(role, lows[i], i, sents.len)
      if sc > bestScore: bestScore = sc; best = i
    taken.add best
  taken.sort()
  for i in taken: result.add shorten(sents[i])
