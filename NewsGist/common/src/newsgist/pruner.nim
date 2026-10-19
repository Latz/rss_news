## Rule-based clause stripping for extreme compression (ratio <= 0.3).
## Heuristic, not a parser: it drops comma-delimited subordinate/attribution
## clauses and filler phrases, keeping the main clause. Falls back to the
## original sentence whenever the result would be too short.
import std/[strutils, unicode]
import ./tokenizer

const
  PruneThreshold* = 0.3
  Triggers = ["obwohl", "währenddessen", "während", "nachdem", "sodass", "so dass",
    "wohingegen", "indem", "laut", "although", "though", "while", "whereas",
    "according to", "after", "which", "who", "where", "whose"]
  AttributionVerbs = ["erfuhr", "bekannt wurde", "berichtet", "mitteilte", "hieß",
    "heißt", "verlautete", "meldete", "reported", "learned", "announced"]
  Fillers = ["wie die redaktion erfuhr", "laut berichten", "währenddessen",
    "according to reports", "as reported", "it was reported that"]

func startsWithWord(seg, trig: string): bool =
  seg.len >= trig.len and seg.startsWith(trig) and
    (seg.len == trig.len or not seg[trig.len].isAlphaAscii)

func isDroppable(segLower: string): bool =
  for t in Triggers:
    if segLower.startsWithWord(t):
      # attribution openers are only a clause when short ("Laut Berichten, ...")
      if t in ["laut", "according to"] and wordCount(segLower) > 6: return false
      return true
  if segLower.startsWithWord("wie") and wordCount(segLower) <= 9:
    for v in AttributionVerbs:
      if v in segLower: return true

func removeFiller(s: string): string =
  result = s
  for f in Fillers:
    let p = result.toLowerAscii.find(f)   # fillers are ASCII-lowered apart from ä/ö
    if p >= 0:
      var e = p + f.len
      while e < result.len and result[e] in {' ', ','}: inc e
      var b = p
      while b > 0 and result[b - 1] in {' ', ','}: dec b
      result = result[0 ..< b] & (if b > 0: " " else: "") & result[e .. ^1]

func capitalizeFirst(s: string): string =
  if s.len == 0: return s
  let r = s.runeAt(0)
  r.toUpper.toUTF8 & s[r.size .. ^1]

func pruneSentence*(sent: string): string =
  ## Core backbone of one sentence, or the sentence itself when pruning would
  ## leave fewer than 3 words.
  var body = sent.strip
  let low0 = body.toLowerAscii
  var hit = "wie " in low0
  for t in Triggers:
    if t in low0: hit = true; break
  if not hit:
    for f in Fillers:
      if f in low0: hit = true; break
  if not hit: return sent                    # nothing to strip: skip all the work
  var tail = ""                              # terminal punctuation and closers
  while body.len > 0 and body[^1] in {'.', '!', '?', '"', '\'', ')'}:
    tail = $body[^1] & tail
    body.setLen body.len - 1
  if body.len == 0: return sent

  var segs: seq[string]
  var cur = 0
  var i = 0
  while i < body.len:
    if body[i] == ',' and i + 1 < body.len and body[i + 1] == ' ':
      segs.add body[cur ..< i]
      cur = i + 2
      i += 2
    else: inc i
  segs.add body[cur .. ^1]

  var kept: seq[string]
  for s in segs:
    if not isDroppable(s.strip.toLowerAscii): kept.add s
  if kept.len == 0: return sent              # never drop everything
  var res = removeFiller(kept.join(", ")).strip(chars = {' ', ','})
  # Triggers can also open the sentence without a comma ("Laut Berichten hat ...").
  for t in ["laut berichten", "according to reports"]:
    if res.toLowerAscii.startsWithWord(t): res = res[t.len .. ^1].strip(chars = {' ', ','})
  if wordCount(res) < 3: return sent
  if res == body: return sent
  capitalizeFirst(res) & tail
