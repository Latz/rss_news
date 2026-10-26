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
  for trigger in Triggers:
    if segLower.startsWithWord(trigger):
      # attribution openers are only a clause when short ("Laut Berichten, ...")
      if trigger in ["laut", "according to"] and wordCount(segLower) > 6: return false
      return true
  if segLower.startsWithWord("wie") and wordCount(segLower) <= 9:
    for verb in AttributionVerbs:
      if verb in segLower: return true

func removeFiller(text: string): string =
  result = text
  for filler in Fillers:
    let position = result.toLowerAscii.find(filler)   # fillers are ASCII-lowered apart from ä/ö
    if position >= 0:
      var stop = position + filler.len
      while stop < result.len and result[stop] in {' ', ','}: inc stop
      var start = position
      while start > 0 and result[start - 1] in {' ', ','}: dec start
      result = result[0 ..< start] & (if start > 0: " " else: "") & result[stop .. ^1]

func capitalizeFirst(text: string): string =
  if text.len == 0: return text
  let rune = text.runeAt(0)
  rune.toUpper.toUTF8 & text[rune.size .. ^1]

func pruneSentence*(sent: string): string =
  ## Core backbone of one sentence, or the sentence itself when pruning would
  ## leave fewer than 3 words.
  var body = sent.strip
  let low0 = body.toLowerAscii
  var hit = "wie " in low0
  for trigger in Triggers:
    if trigger in low0: hit = true; break
  if not hit:
    for filler in Fillers:
      if filler in low0: hit = true; break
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
  for segment in segs:
    if not isDroppable(segment.strip.toLowerAscii): kept.add segment
  if kept.len == 0: return sent              # never drop everything
  var res = removeFiller(kept.join(", ")).strip(chars = {' ', ','})
  # Triggers can also open the sentence without a comma ("Laut Berichten hat ...").
  for trigger in ["laut berichten", "according to reports"]:
    if res.toLowerAscii.startsWithWord(trigger): res = res[trigger.len .. ^1].strip(chars = {' ', ','})
  if wordCount(res) < 3: return sent
  if res == body: return sent
  capitalizeFirst(res) & tail
