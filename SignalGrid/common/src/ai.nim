## AI rating of headlines (OpenAI Chat Completions or any compatible endpoint), ported from newsboard.
## All new stories of a refresh go out in ONE request, each reduced to `id|source code|age|title|snippet`;
## the model answers with strict JSON: category, importance 1-10, one-line summary, a `story_ref` that
## clusters the same event, a neutral headline, timeless flag and content type.
##
## Everything except `rateBatch` is pure and unit-tested without network. Any failure (no key, transport,
## HTTP, refusal, malformed JSON) is reported as `ok = false`; the stories keep their local ranking.
import std/[json, strutils, sequtils, tables, sets, math, os, algorithm, hashes]
from std/unicode import toLower, runeLen
from regex import Regex2, re2, contains, RegexError
import types, http, analytics

const
  MaxTitleChars* = 200
  MaxAiTries* = 2          ## failed attempts per story before it stays unrated for good
  KnownIdBase* = 1000      ## ids of already-rated context stories start above this
  MaxKnown* = 12
  KnownMaxAgeSecs* = 24 * 3600
  MaxKnownTitleChars* = 80
  MaxHeadlineChars* = 140
  MaxInterestChars* = 600
  MaxCategoryChars* = 24
  FallbackCategory* = "Misc"
  ContentTypes* = ["standard", "breaking", "analysis", "roundup", "sponsored"]
  CtStandard* = 0'u8
  CtBreaking* = 1'u8
  CtAnalysis* = 2'u8
  CtRoundup* = 3'u8
  CtSponsored* = 4'u8
  UnratedBase* = 4.0
  HeuristicMax* = 7
  MaxBonus* = 2.0                    # cap on the summed positive ranking bonuses

type
  AiCfg* = object
    enabled*: bool
    api*: string             ## request style: "openai" (chat completions, also Mistral, Groq, Ollama, OpenRouter ...) or "anthropic"
    baseUrl*, model*, apiKey*, interests*, lang*: string
    textLang*: string        ## language of summary / headline; "" = the language of each story's title
    keywords*: bool          ## ask for language-neutral keywords (coverage and clustering across languages)
    keyEnv*: string          ## environment variable holding the key when `apiKey` is empty
    jsonMode*: string        ## openai style: "schema" (strict json_schema), "object" (json_object) or "none"
    maxTokens*: int          ## answer limit (required by the anthropic style)
    headers*: seq[(string, string)]   ## extra request headers
    maxBatch*, timeoutSec*, snippetChars*, maxAgeHours*, minScore*: int
    excluded*: seq[string]

  AiItem* = object
    id*: int                 ## position within the batch (1-based), echoed back by the model
    source*, age*, title*, snippet*: string

  AiRating* = object
    id*: int
    category*: string
    score*: float            ## 1.00 .. 10.00, two decimals
    summary*, headline*, keywords*: string
    storyRef*: int
    contentType*: uint8
    timeless*: bool

  AiOutcome* = object
    ok*: bool
    error*: string
    ratings*: seq[AiRating]
    groups*: seq[seq[int]]   ## merge step: batch ids the model calls the same event
    promptTokens*, cachedTokens*, completionTokens*: int

proc defaultAiCfg*(): AiCfg =
  ## No provider is built in: url, model and key come from feeds.txt (`@aiurl`, `@aimodel`, `@aikey` / `@aikeyenv`).
  AiCfg(enabled: false, api: "openai", jsonMode: "schema", maxTokens: 4096, lang: "English",
        maxBatch: 40, timeoutSec: 60, snippetChars: 200, maxAgeHours: 36, minScore: 0,
        excluded: @[], keywords: true)

proc effectiveKey*(config: AiCfg): string =
  if config.apiKey.len > 0: config.apiKey
  elif config.keyEnv.len > 0: getEnv(config.keyEnv)
  else: ""

proc aiProblem*(config: AiCfg): string =
  ## What is missing before a request can go out ("" = nothing).
  if config.baseUrl.strip.len == 0: "no url"
  elif config.model.strip.len == 0: "no model"
  elif effectiveKey(config).len == 0: "no key"
  else: ""

proc aiAvailable*(config: AiCfg): bool = config.enabled and aiProblem(config).len == 0

proc fmtTok*(n: int): string =
  ## 999 -> "999", 1234 -> "1.2k", 1500000 -> "1.5M"
  if n < 1000: $n
  elif n < 999_950: formatFloat(n / 1000, ffDecimal, 1) & "k"
  else: formatFloat(n / 1_000_000, ffDecimal, 1) & "M"

proc usageLine*(inTok, cachedTok, outTok: int): string =
  ## "in 12.3k (64% cached)  out 1.2k"
  result = "in " & fmtTok(inTok)
  if cachedTok > 0 and inTok > 0:
    result.add " (" & $min(100, cachedTok * 100 div inTok) & "% cached)"
  result.add "  out " & fmtTok(outTok)

proc clip*(text: string, maxChars: int): string =
  ## Cuts to at most `maxChars` bytes without splitting a UTF-8 sequence; prefers a sentence end, then a
  ## word boundary (each only if that costs at most a fifth of the budget); a cut text gets "...".
  let trimmed = text.strip()
  if trimmed.len <= maxChars: return trimmed
  var cut = maxChars
  while cut > 0 and (trimmed[cut].ord and 0xC0) == 0x80: dec cut
  let floor = maxChars * 4 div 5
  var sentenceEnd = -1
  var wordEnd = -1
  for pos in countdown(cut - 1, floor):
    if pos < 0: break
    if trimmed[pos] in {'.', '!', '?'} and (pos + 1 >= trimmed.len or trimmed[pos + 1] == ' '):
      sentenceEnd = pos + 1
      break
    if wordEnd < 0 and trimmed[pos] == ' ': wordEnd = pos
  if sentenceEnd > 0: return trimmed[0 ..< sentenceEnd]
  if wordEnd > 0: cut = wordEnd
  trimmed[0 ..< cut].strip() & "..."

# ---------------------------------------------------------------- local pre-filters
const AdMarkers = ["anzeige", "sponsored content", "sponsored", "advertorial", "werbung", "promoted",
                   "gesponsert", "partnerinhalt", "partner-content", "bezahlte partnerschaft", "paid post"]

proc startsWithMarker(text: string): bool =
  let normalized = text.toLowerAscii().strip(trailing = false, chars = Whitespace + {'[', '(', '*', '#', '|', '-', ':'})
  for marker in AdMarkers:
    if not normalized.startsWith(marker): continue
    let rest = normalized[marker.len .. ^1].strip(trailing = false, chars = {' '})
    if rest.len == 0 or rest[0] in {':', ']', ')', '|', '-', '*'}: return true
  false

proc isAdvertising*(title, summary: string): bool =
  ## "Anzeige: ...", "[Werbung] ..." or "... (Anzeige)" -- markers only count at the start or as a whole tag.
  if startsWithMarker(title) or startsWithMarker(summary): return true
  let lowered = title.toLowerAscii()
  for marker in AdMarkers:
    if ("[" & marker & "]") in lowered or ("(" & marker & ")") in lowered: return true
  false

var ignoreRx {.threadvar.}: Table[string, Regex2]   # compiled `/regex/` entries; a bad one is simply absent

proc isRegexEntry*(entry: string): bool = entry.len >= 3 and entry[0] == '/' and entry[^1] == '/'

proc validIgnore*(entry: string): string =
  ## "" = fine, else why the `/regex/` entry does not compile (plain words are always fine).
  if not entry.isRegexEntry: return ""
  try: discard re2("(?i)" & entry[1 .. ^2])
  except RegexError as x: return x.msg

proc isExcluded*(title: string, excluded: openArray[string]): bool =
  ## Entries are lowercase words (substring of the lowercased title) or `/regex/` (case-insensitive, on the title).
  if excluded.len == 0: return false
  let lowered = title.toLower
  for entry in excluded:
    if entry.len == 0: continue
    if entry.isRegexEntry:
      if entry notin ignoreRx:
        try: ignoreRx[entry] = re2("(?i)" & entry[1 .. ^2])
        except RegexError: continue
      if title.contains(ignoreRx[entry]): return true
    elif entry in lowered: return true

# ---------------------------------------------------------------- prompt
proc ageLabel*(secs: int64): string =
  if secs < 0: "just now"
  elif secs < 3600: $max(secs div 60, 1) & " min ago"
  elif secs < 86400: $(secs div 3600) & " h ago"
  else:
    let days = secs div 86400
    $days & (if days == 1: " day ago" else: " days ago")

proc toAiItems*(stories: seq[Story], idx: seq[int], feedNames: seq[string], now: int64,
                snippetChars: int): seq[AiItem] =
  ## `feedNames[f]` is the name of feed `f`.
  for pos, storyIndex in idx:
    let story = stories[storyIndex]
    result.add AiItem(id: pos + 1, source: feedNames[story.feed].replace("|", "/"),
                      age: ageLabel(now - story.t),
                      title: clip(story.title, MaxTitleChars).replace("|", "/"),
                      snippet: (if snippetChars > 0: clip(story.summary, snippetChars).replace("|", "/") else: ""))

proc words(text: string): HashSet[string] =
  var cur = ""
  for ch in text.toLowerAscii:
    if ch in {'a' .. 'z', '0' .. '9'} or ch.ord > 127: cur.add ch
    else:
      if cur.len >= 4: result.incl cur
      cur.setLen 0
  if cur.len >= 4: result.incl cur

proc contentWords(story: Story): HashSet[string] =
  let summaryWords = words(story.summary)
  result = words(story.title)
  var n = 0
  for w in summaryWords:
    if n >= 30: break
    result.incl w
    inc n
  for w in words(story.kw): result.incl w

proc plausiblySameStory*(first, second: HashSet[string]): bool =
  ## At least 3 shared words or 12 % overlap -- generous on purpose, the model makes the real call.
  if first.len == 0 or second.len == 0: return false
  let shared = card(first * second)
  shared >= 3 or shared.float / (first.len + second.len - shared).float >= 0.12

proc eligibleForAi*(s: Story, config: AiCfg, now: int64): bool =
  config.maxAgeHours <= 0 or now - s.t <= config.maxAgeHours.int64 * 3600

proc pendingForAi*(stories: seq[Story], config: AiCfg, now: int64): seq[int] =
  ## Indices still worth sending (stories are kept newest-first): unrated, not out of retries, not folded,
  ## not too old, not excluded; advertising is rated locally by `markJunk` first. Capped at maxBatch.
  for i, story in stories:
    if result.len >= config.maxBatch: break
    if config.maxAgeHours > 0 and now - story.t > config.maxAgeHours.int64 * 3600: break   # newest-first: the rest is older
    if not story.aiDone and story.aiTries < MaxAiTries.uint8 and story.lead == 0 and eligibleForAi(story, config, now) and
       not isExcluded(story.title, config.excluded):
      result.add i

proc markJunk*(stories: var seq[Story], config: AiCfg, now: int64): int =
  ## Advertising never costs a token: rated sponsored / score 1 locally. Returns how many were marked.
  for story in stories.mitems:
    if config.maxAgeHours > 0 and now - story.t > config.maxAgeHours.int64 * 3600: break
    if not story.aiDone and isAdvertising(story.title, story.summary):
      story.aiDone = true
      story.score = 100
      story.ctype = CtSponsored
      inc result

proc knownContext*(stories: seq[Story], feedNames: seq[string], exclude: seq[int], newIdx: seq[int],
                   now: int64): tuple[items: seq[AiItem], indices: seq[int]] =
  ## Recently rated story leads sent as clustering context (newest-first `stories`).
  ## Only leads that look related to at least one new story are sent.
  var newWords: seq[HashSet[string]]
  for i in newIdx: newWords.add contentWords(stories[i])
  for i, cand in stories:
    if result.items.len >= MaxKnown: break
    if now - cand.t > KnownMaxAgeSecs: break
    if i in exclude or not cand.aiDone or cand.lead != 0 or cand.ctype == CtSponsored: continue
    if newWords.len > 0:
      let candidateWords = contentWords(cand)
      if not newWords.anyIt(plausiblySameStory(candidateWords, it)): continue
    result.items.add AiItem(id: KnownIdBase + 1 + result.items.len, source: feedNames[cand.feed].replace("|", "/"),
                            age: ageLabel(now - cand.t), title: clip(cand.title, MaxKnownTitleChars).replace("|", "/"))
    result.indices.add i

proc sourceCodes*(items, known: seq[AiItem]): tuple[codes: Table[string, string], legend: string] =
  var parts: seq[string]
  result.codes = initTable[string, string]()
  for item in items & known:
    if item.source.len > 0 and not result.codes.hasKey(item.source):
      let code = "S" & $(result.codes.len + 1)
      result.codes[item.source] = code
      parts.add code & "=" & item.source
  result.legend = if parts.len > 0: "Sources: " & parts.join(", ") & "\n" else: ""

proc cleanKeywords*(raw: string): string =
  ## At most 4 lowercase keywords of at most 24 characters, joined by ", ".
  var parts: seq[string]
  for part in raw.split({',', ';'}):
    let w = part.strip.toLowerAscii
    if w.len > 0 and w.len <= 24 and w notin parts: parts.add w
    if parts.len >= 4: break
  parts.join(", ")

proc systemPrompt*(lang: string, textLang = "", keywords = true): string =
  ## Static text (languages and the keywords switch are the only variables) so the provider can cache the longest prefix.
  ## Category in `lang`; summary and headline in `textLang`, or in the language of each story's title when empty.
  let languageLine = if textLang.len > 0: textLang else: "the language of the story's title (German title: German, English title: English, ...)"
  let wExample = if keywords: ",\"w\":\"merz, budget, germany\"" else: ""
  let wDef = if keywords:
    "\"w\":\"keywords: 2-4 specific names (people, places, organisations, products) of the story as lowercase English words, comma-separated, translated to English if needed; no generic words such as news, government, market\",\n"
    else: ""
  """Editor: prioritises headlines. Input per line: id|source code|age|title|teaser (codes: "Sources:"). Output ONLY JSON, one entry per id to rate, do not rate known stories (ids > 1000). Write the category in {lang}, summary and headline in {tlang}:
{"items":[{"i":1,"c":"Category","s":7,"u":"","r":0,"h":"","t":false,"k":"standard"@@WEX@@}]}
{"i":"id",
"c":"category: 1-2 words in {lang}, the topic of the story; use an existing category (exact name) ONLY if the story clearly belongs there by content - a country or region counts only if the story is about it, never because of the source's origin or language; otherwise, if fewer than 8 categories exist, create a new one, else the literal word Misc",
"s":"importance_score 1.00-10.00, a decimal with 2 decimals (e.g. 6.35) so that similar stories get different values: 9-10 crisis, disaster, breaking news, very broad impact; 7-8 nationally significant; 4-6 routine, background, analysis; 1-3 local, tabloid, advertising. Use the whole scale, mostly 3-6",
"u":"one_line_summary: one sentence in {tlang}, max. 120 characters, without repeating the title; ONLY if s >= 6, otherwise empty",
"r":"story_ref: the same concrete event in several lines (known ones too): give all of them the id of the most informative one (prefer known ones), otherwise their own id",
"h":"headline: neutral headline in {tlang}, max. 90 characters; ONLY if s >= 7 or r != i, otherwise empty",
"t":"timeless: true ONLY for an exclusive interview or in-depth analysis whose value does not decay with the day",
@@WDEF@@"k":"content_type: breaking (breaking news, first report) / analysis (in-depth analysis with own research) / roundup (link dump, review, podcast) / sponsored (advertising, giveaway) / standard (the rest, when in doubt)"}
Rules:
{"Age":"s rates independently of age (the app factors in freshness itself: bonus < 6 h, penalty > 24 h); use the time only for dates in the title",
"Penalty":"s -2 (min. 1) for opinion pieces (comment, column), clickbait (superlatives, question as headline), stories without substance (nothing new, empty teaser); in addition to the bands",
"Interests":"matching stories higher, do not downgrade the others"}

Calibration examples [title,age,s]:
[["Severe earthquake shakes major city, hundreds feared dead","1 h",9.85],
["Parliament passes law with noticeable consequences for millions of households","3 h",7.40],
["Study: industry expects slightly rising sales","5 h",5.15],
["Manufacturer releases software update","2 h",3.30],
["Local club celebrates 50th anniversary","4 h",1.20]]""".replace("@@WEX@@", wExample).replace("@@WDEF@@", wDef)
  .replace("{tlang}", languageLine).replace("{lang}", lang)

proc buildRequestBody*(items: seq[AiItem], categories: seq[string], config: AiCfg,
                       known: seq[AiItem] = @[], timeLine = ""): string =
  let cats = categories.filterIt(it.len > 0)
  let interest = clip(config.interests.replace('\n', ' ').replace('\r', ' '), MaxInterestChars)
  let (codes, legend) = sourceCodes(items, known)
  template code(source: string): string = codes.getOrDefault(source, "S0")
  var lines = ""
  for item in items:
    lines.add $item.id & "|" & code(item.source) & "|" & (if item.age.len > 0: item.age else: "unknown") & "|" &
              item.title & "|" & item.snippet & "\n"
  var knownBlock = ""
  if known.len > 0:
    knownBlock = "Known (story_ref only):\n"
    for k in known:
      knownBlock.add $k.id & "|" & code(k.source) & "|" & (if k.age.len > 0: k.age else: "unknown") & "|" & k.title & "\n"
  # Short property names: the model repeats them for every item, and output tokens are the expensive ones.
  let itemProps = %*{
    "i": {"type": "integer"}, "c": {"type": "string"}, "s": {"type": "number"}, "u": {"type": "string"},
    "r": {"type": "integer"}, "h": {"type": "string"}, "t": {"type": "boolean"},
    "k": {"type": "string", "enum": ContentTypes}}
  var required = @["i", "c", "s", "u", "r", "h", "t", "k"]
  if config.keywords:
    itemProps["w"] = %*{"type": "string"}
    required.add "w"
  let schema = %*{
    "type": "object",
    "properties": {"items": {"type": "array", "items": {
      "type": "object", "properties": itemProps, "required": required,
      "additionalProperties": false}}},
    "required": ["items"],
    "additionalProperties": false}
  # static lines first, then the ones that change per request (keeps the cacheable prefix long)
  let user = "Categories: [" & cats.join(", ") & "]\n" &
             (if interest.len > 0: "Interests: " & interest & "\n" else: "") &
             (if timeLine.len > 0: "Time: " & timeLine & "\n" else: "") &
             legend & knownBlock & "New:\n" & lines
  if config.api == "anthropic":
    return $(%*{
      "model": config.model,
      "max_tokens": config.maxTokens,
      "temperature": 0,
      "system": systemPrompt(config.lang, config.textLang, config.keywords),
      "messages": [{"role": "user", "content": user}]})
  var body = %*{
    "model": config.model,
    "temperature": 0,
    "messages": [
      {"role": "system", "content": systemPrompt(config.lang, config.textLang, config.keywords)},
      {"role": "user", "content": user}]}
  case config.jsonMode
  of "object": body["response_format"] = %*{"type": "json_object"}
  of "none": discard
  else:
    body["response_format"] = %*{"type": "json_schema",
                                 "json_schema": {"name": "headline_ratings", "strict": true, "schema": schema}}
  $body

# ---------------------------------------------------------------- response
proc cleanCategory*(raw: string, known: seq[string] = @[]): string =
  let single = raw.splitWhitespace().join(" ")
  let clipped = if single.len > MaxCategoryChars: clip(single, MaxCategoryChars).strip(chars = {'.', ' '}) else: single
  if clipped.len == 0: return FallbackCategory
  for synonym in ["other", "misc", "miscellaneous", "others", "sonstige", "sonstiges"]:
    if clipped.toLowerAscii == synonym: return FallbackCategory
  for name in known:
    if name.toLowerAscii == clipped.toLowerAscii: return name
  clipped

proc unwrapJson*(content: string): string =
  ## Keeps the text from the first `{` to the last `}` (to the end when it was cut off): tolerates a ```json fence.
  let first = content.find('{')
  if first < 0: return content
  let last = content.rfind('}')
  if last > first: content[first .. last] else: content[first .. ^1]

proc salvageItems*(text: string): seq[JsonNode] =
  ## For a cut-off answer: every complete object of the "items" array is parsed on its own.
  let marker = text.find("\"items\"")
  if marker < 0: return
  let arrayStart = text.find('[', marker)
  if arrayStart < 0: return
  var depth = 0
  var objectStart = -1
  var inString, escaped = false
  for pos in arrayStart + 1 ..< text.len:
    let ch = text[pos]
    if inString:
      if escaped: escaped = false
      elif ch == '\\': escaped = true
      elif ch == '"': inString = false
      continue
    case ch
    of '"': inString = true
    of '{':
      if depth == 0: objectStart = pos
      inc depth
    of '}':
      if depth > 0:
        dec depth
        if depth == 0 and objectStart >= 0:
          try: result.add parseJson(text[objectStart .. pos])
          except JsonParsingError: discard
          objectStart = -1
    of ']':
      if depth == 0: break
    else: discard

proc replyText(root: JsonNode): tuple[text: string, refused: bool] =
  if root.hasKey("content") and root["content"].kind == JArray:    # anthropic messages
    for part in root["content"].elems:
      if part{"type"}.getStr() == "text": result.text.add part{"text"}.getStr()
    result.refused = root{"stop_reason"}.getStr() == "refusal"
  else:                                                            # openai chat completions
    let message = root["choices"][0]["message"]
    if message.hasKey("refusal") and message["refusal"].kind == JString and message["refusal"].str.len > 0:
      result.refused = true
    else: result.text = message["content"].getStr()

proc readUsage(root: JsonNode, result: var AiOutcome) =
  if not root.hasKey("usage") or root["usage"].kind != JObject: return
  let usage = root["usage"]
  if usage.hasKey("input_tokens"):                  # anthropic: cached reads / writes are reported separately
    result.cachedTokens = usage{"cache_read_input_tokens"}.getInt(0)
    result.promptTokens = usage["input_tokens"].getInt(0) + result.cachedTokens + usage{"cache_creation_input_tokens"}.getInt(0)
    result.completionTokens = usage{"output_tokens"}.getInt(0)
  else:
    result.promptTokens = usage{"prompt_tokens"}.getInt(0)
    result.completionTokens = usage{"completion_tokens"}.getInt(0)
    result.cachedTokens = usage{"prompt_tokens_details"}{"cached_tokens"}.getInt(0)

proc parseAiResponse*(body: string, validIds: seq[int], categories: seq[string],
                      knownIds: seq[int] = @[]): AiOutcome =
  ## Entries with unknown ids are dropped, scores clamped to 1..10. Fails (ok=false) when no usable rating results.
  let known = categories.filterIt(it.len > 0)
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      let errorMessage = if root["error"].kind == JObject and root["error"].hasKey("message"): root["error"]["message"].getStr()
              else: "API error"
      return AiOutcome(ok: false, error: errorMessage.splitLines()[0])
    let reply = replyText(root)
    if reply.refused: return AiOutcome(ok: false, error: "refused")
    let contentText = unwrapJson(reply.text)
    var entries: seq[JsonNode]
    try:
      let content = parseJson(contentText)
      if content.kind == JObject and content.hasKey("items") and content["items"].kind == JArray:
        entries = content["items"].elems
    except JsonParsingError:
      entries = salvageItems(contentText)
    for entry in entries:
      if entry.kind != JObject or not entry.hasKey("i") or entry["i"].kind != JInt: continue
      if not entry.hasKey("s") or entry["s"].kind notin {JInt, JFloat}: continue
      let id = entry["i"].getInt()
      if id notin validIds: continue
      var storyRef = entry{"r"}.getInt(0)
      if storyRef != id and storyRef notin validIds and storyRef notin knownIds: storyRef = 0
      let rawType = entry{"k"}.getStr()
      let contentTypeIndex = ContentTypes.find(rawType)
      result.ratings.add AiRating(id: id, category: cleanCategory(entry{"c"}.getStr(), known),
                                  score: round(clamp(entry["s"].getFloat(), 1.0, 10.0) * 100.0) / 100.0,   # two decimals
                                  summary: entry{"u"}.getStr().strip(), storyRef: storyRef,
                                  headline: clip(entry{"h"}.getStr(), MaxHeadlineChars),
                                  keywords: cleanKeywords(entry{"w"}.getStr()),
                                  timeless: entry{"t"}.getBool(false),
                                  contentType: (if contentTypeIndex >= 0: contentTypeIndex.uint8 else: CtStandard))
    result.ok = result.ratings.len > 0
    if not result.ok: result.error = "no usable ratings"
    readUsage(root, result)
  except CatchableError as err:
    result = AiOutcome(ok: false, error: "bad response: " & err.msg.splitLines()[0])

proc applyRatings*(stories: var seq[Story], indices: seq[int], outcome: AiOutcome, knownIdx: seq[int] = @[]) =
  ## `indices[i]` is the story index of batch id i+1 (-1 if it vanished); `knownIdx[k]` that of context id
  ## KnownIdBase+1+k. On success rated stories get their fields and are folded by story_ref; unrated ones in the
  ## batch count one failed try. On failure every story in the batch counts one. Raw RSS fields are never touched.
  var rated = newSeq[bool](indices.len)
  if outcome.ok:
    template storyIdx(id: int): int =
      (if id >= 1 and id <= indices.len: indices[id - 1]
       elif id > KnownIdBase and id - KnownIdBase - 1 < knownIdx.len: knownIdx[id - KnownIdBase - 1]
       else: -1)
    for rating in outcome.ratings:
      let storyIndex = storyIdx(rating.id)
      if storyIndex < 0 or rating.id > indices.len: continue
      let story = addr stories[storyIndex]
      story.aiDone = true
      story.score = uint16(round(rating.score * 100.0))
      story.aiSum = rating.summary
      story.cat = rating.category
      story.hero = rating.headline
      story.kw = rating.keywords
      story.timeless = rating.timeless
      story.ctype = rating.contentType
      rated[rating.id - 1] = true
    for rating in outcome.ratings:
      let storyIndex = storyIdx(rating.id)
      if storyIndex < 0 or rating.id > indices.len or rating.storyRef == 0 or rating.storyRef == rating.id: continue
      let targetIndex = storyIdx(rating.storyRef)
      if targetIndex < 0 or targetIndex == storyIndex: continue
      var lead = targetIndex                                   # a lead that was itself folded: use its lead
      if stories[lead].lead != 0:
        for k in 0 ..< stories.len:
          if stories[k].id == stories[lead].lead:
            lead = k
            break
      if lead == storyIndex: continue
      let leadId = stories[lead].id
      for k in 0 ..< stories.len:                     # the story's own followers follow it to the new lead
        if k != storyIndex and stories[k].lead == stories[storyIndex].id: stories[k].lead = leadId
      stories[storyIndex].lead = leadId
  for slot, idx in indices:
    if idx >= 0 and not rated[slot]: inc stories[idx].aiTries

# ---------------------------------------------------------------- duplicates
const SameTitleSecs = 48 * 3600   ## further apart, an equal headline is a recurring column, not the same report

proc titleKey(title: string): string =
  for word in unicode.toLower(title).splitWhitespace():
    if result.len > 0: result.add ' '
    result.add word

const
  SameKeywords = 3                  ## shared AI keywords that make two reports one story, in any language
  SameKeywordSecs = 24 * 3600

proc keywordTokens*(s: Story): seq[seq[string]] =
  ## The stemmed words of each keyword: "government shutdowns" -> govern, shutd. The model writes keywords
  ## in English or, now and then, in the story's language; the stems make both meet.
  for keyword in s.kw.split(','):
    var words: seq[string]
    for word in unicode.toLower(keyword).split({' ', '-', '/', '.'}):
      if word.runeLen < 3: continue                 # stem(): serbien / serbia / serbischer -> serbi
      let wordStem = stem(word)
      if wordStem notin words: words.add wordStem
    if words.len > 0: result.add words

proc sharedKeywords*(a, b: seq[seq[string]]): int =
  ## Keywords of `a` that share a stem with one of `b`: "shutdown" matches "government shutdown",
  ## "serbien" matches "serbia", but "new york" stays one keyword.
  for keyword in a:
    block search:
      for other in b:
        for word in keyword:
          if word in other:
            inc result
            break search

proc sameKeywords(first, second: seq[seq[string]]): bool =
  ## Enough shared keywords, counted from both sides ("explosives factory" may match "explosion" one way only).
  min(sharedKeywords(first, second), sharedKeywords(second, first)) >= SameKeywords

proc sameStory*(a, b: Story): bool =
  ## Folded together by the AI, the same headline, or enough shared keywords.
  if abs(a.t - b.t) <= SameKeywordSecs and sameKeywords(keywordTokens(a), keywordTokens(b)): return true
  (if a.lead != 0: a.lead else: a.id) == (if b.lead != 0: b.lead else: b.id) or
    (abs(a.t - b.t) <= SameTitleSecs and titleKey(a.title) == titleKey(b.title))

type FoldInfo = object
  ## What folding needs of one story, kept between list rebuilds (a feed may still correct a title).
  title: string                   # the title `key` and `stems` were made from
  key: Hash                       # of the normalised headline
  kw: string                      # the keywords `keywords` was split from
  keywords: seq[seq[string]]
  hasStems: bool
  stems: seq[string]              # title stems, for folding without the AI

var foldCache {.threadvar.}: Table[uint64, FoldInfo]

proc foldInfos(stories: seq[Story], withStems: bool): seq[ptr FoldInfo] =
  ## One entry per story, in story order. The pointers stay valid until the next call.
  if foldCache.len > 4 * stories.len + 1000: foldCache.clear()   # stories that dropped out pile up otherwise
  for s in stories:
    if s.id notin foldCache:
      foldCache[s.id] = FoldInfo(title: s.title, key: hash(titleKey(s.title)), kw: s.kw, keywords: keywordTokens(s))
  for s in stories:
    let info = addr foldCache[s.id]
    if info.title != s.title:
      info.title = s.title
      info.key = hash(titleKey(s.title))
      info.hasStems = false
    if info.kw != s.kw:
      info.kw = s.kw
      info.keywords = keywordTokens(s)
    if withStems and not info.hasStems:
      info.stems = titleStems(s.title)
      info.hasStems = true
    result.add info

proc foldDuplicates*(stories: seq[Story], view: var seq[int32], hideRead: bool, byTitle = false) =
  ## One row per story: the first in view order stays. With `hideRead` a read (unstarred) story also
  ## swallows its unread copies. `byTitle` (for use without the AI) also folds reports whose titles share
  ## enough rare word stems; a folded row still catches its own copies. Nothing is changed in `stories`.
  let info = foldInfos(stories, byTitle)
  var groups = initHashSet[uint64]()
  var titles = initTable[Hash, seq[int64]]()
  var stems = initTable[string, seq[int32]]()     # keyword stem -> rows that carry it
  var rowStory: seq[int32]                        # story of each such row
  var sharedCount, sharedStamp, hitStamp: seq[int32]   # per row: keyword count for the current story
  var query, keywordStamp = 0'i32
  template group(s: Story): uint64 = (if s.lead != 0: s.lead else: s.id)
  proc seenAlready(index: int): bool =
    let s = stories[index]
    if group(s) in groups: return true
    titles.withValue(info[index].key, times):
      for t in times[]:
        if abs(t - s.t) <= SameTitleSecs: return true
  proc remember(index: int) =
    let s = stories[index]
    groups.incl group(s)
    titles.mgetOrPut(info[index].key, @[]).add s.t
    for keyword in info[index].keywords:
      for keywordStem in keyword: stems.mgetOrPut(keywordStem, @[]).add int32(rowStory.len)
    rowStory.add int32(index)
    sharedCount.add 0
    sharedStamp.add 0
    hitStamp.add 0
  proc keywordsSeen(index: int): bool =
    let mine = info[index].keywords
    if mine.len < SameKeywords: return false
    inc query
    for keyword in mine:
      inc keywordStamp                            # a keyword counts once per row, whichever of its stems matched
      for keywordStem in keyword:
        stems.withValue(keywordStem, rows):
          for row in rows[]:
            if hitStamp[row] == keywordStamp: continue
            hitStamp[row] = keywordStamp
            if sharedStamp[row] != query:
              sharedStamp[row] = query
              sharedCount[row] = 0
            inc sharedCount[row]
            let other = rowStory[row]
            if sharedCount[row] >= SameKeywords and abs(stories[other].t - stories[index].t) <= SameKeywordSecs and
               sameKeywords(mine, info[other].keywords): return true
  if hideRead:
    for i, s in stories:
      if s.read and not s.star: remember(i)
  var titleIndex: TitleIndex
  if byTitle:
    var titleStemsOf: seq[seq[string]]
    var times: seq[int64]
    for v in view:
      titleStemsOf.add info[v].stems
      times.add stories[v].t
    titleIndex = initTitleIndex(titleStemsOf, times)
  var n = 0
  for pos, v in view:
    var similar = false
    if byTitle:
      similar = titleIndex.similarTitle(pos, SameTitleSecs)
      titleIndex.add(pos)
    if similar or seenAlready(v.int) or keywordsSeen(v.int):
      groups.incl group(stories[v])               # its AI followers go with it
      continue
    remember(v.int)
    view[n] = v
    inc n
  view.setLen n

proc endpointUrl*(config: AiCfg): string =
  ## The request URL: the base URL plus /chat/completions (openai style) or /messages (anthropic style);
  ## a base URL that already ends with that path is used as it is.
  let base = config.baseUrl.strip().strip(chars = {'/'})
  let path = if config.api == "anthropic": "/messages" else: "/chat/completions"
  if base.endsWith(path): base else: base & path

proc requestHeaders*(config: AiCfg, key: string): tuple[bearer: string, headers: seq[(string, string)]] =
  ## Authentication per API style. The key "none" sends no credentials (local servers).
  let useKey = key.toLowerAscii != "none"
  if config.api == "anthropic":
    if useKey: result.headers.add ("x-api-key", key)
    result.headers.add ("anthropic-version", "2023-06-01")
  elif useKey:
    result.bearer = key
  result.headers.add config.headers

proc rateBatch*(config: AiCfg, items: seq[AiItem], categories: seq[string], known: seq[AiItem] = @[],
                timeLine = ""): AiOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread (everything comes in by value).
  if items.len == 0: return AiOutcome(ok: false, error: "nothing to rate")
  let key = effectiveKey(config)
  if not config.enabled or aiProblem(config).len > 0: return AiOutcome(ok: false, error: aiProblem(config))
  try:
    let (bearer, headers) = requestHeaders(config, key)
    let response = httpPostJson(endpointUrl(config), bearer, buildRequestBody(items, categories, config, known, timeLine),
                         false, config.timeoutSec * 1000, headers)
    if response.err.len > 0: return AiOutcome(ok: false, error: response.err)
    if response.status != 200 and response.body.len == 0: return AiOutcome(ok: false, error: "HTTP " & $response.status)
    result = parseAiResponse(response.body, items.mapIt(it.id), categories, known.mapIt(it.id))
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $response.status
  except CatchableError as err:
    result = AiOutcome(ok: false, error: err.msg.splitLines()[0])

# ---------------------------------------------------------------- ranking
proc timeAdjust(age: int64, timeless: bool): float =
  ## Freshness: +1 for a brand-new story, falling linearly to -2 at 48 h (0 at 16 h); timeless stories keep the bonus
  ## but get no penalty. Continuous, so stories of the same AI score still rank apart by age.
  let fresh = 1.0 - 3.0 * min(1.0, age.float / (48 * 3600).float)
  if timeless: max(0.0, fresh) else: fresh

proc heuristicScore*(mentions: int, age: int64): float =
  ## Ranking without an AI score: coverage, scaled down with age (to a quarter at 27 h), 1..HeuristicMax.
  let fresh = clamp(1.0 - age.float / (36 * 3600).float, 0.25, 1.0)
  clamp(UnratedBase * (1.0 + 0.5 * float(max(1, mentions) - 1)) * fresh, 1.0, HeuristicMax.float)

proc aiScore*(s: Story): float =
  ## The stored AI score as a number (kept in hundredths, two decimals); 0 = not rated.
  s.score.float / 100.0

proc effScore*(s: Story, now: int64): float =
  ## Fine-grained ranking value (many decimals, at least 1, no upper clamp so top stories keep their order):
  ## AI score + bonuses (cross-source up to +2, breaking/analysis +1; together at most +2, so stacked bonuses cannot
  ## inflate ratings) + freshness (+1 new .. -2 at 48 h, outside the cap so new stories always gain). Unrated: a local
  ## heuristic from coverage and age, capped at 7 so it stays below confident AI ratings. The interface shows `effInt`;
  ## sorting uses this value.
  let age = max(0'i64, now - s.t)
  if not s.aiDone or s.score == 0:
    return heuristicScore(s.cover.int, age)
  var bonus = float(min(max(1, s.cover.int) - 1, 2))
  if s.ctype in {CtBreaking, CtAnalysis}: bonus += 1.0
  var entry = max(1.0, aiScore(s) + min(bonus, MaxBonus) + timeAdjust(age, s.timeless))
  if s.ctype == CtRoundup: entry = min(entry, 5.0)
  entry

proc effInt*(s: Story, now: int64): int =
  ## What the interface shows: the ranking value as a whole number 1..10.
  clamp(int(round(effScore(s, now))), 1, 10)

proc hiddenByAi*(s: Story, config: AiCfg, now: int64): bool =
  ## Sponsored and excluded stories, and rated stories below the minimum score, drop out of the list.
  if isExcluded(s.title, config.excluded): return true
  if not s.aiDone: return false
  if s.cat.len > 0 and isExcluded(s.cat, config.excluded): return true   # ignore also matches the AI category
  if s.ctype == CtSponsored: return true
  config.minScore > 0 and effInt(s, now) < config.minScore

# ---------------------------------------------------------------- merge step
const
  ClusterSize* = 40                 ## rows per request; with more the model starts mixing up the ids
  MergeSecs = 48 * 3600             ## a big story runs longer than a day; the model checks each merge
  MergeKeywords = 2                 ## what two stories must share to believe the model (1 merged too much)
  ClusterFresh = 30                 ## of those, uncompared ones per keyword, the rest stays for compared ones
  ClusterPrompt = """You find duplicate news. Input per line: id|English keywords|headline (any language); the keywords are language-neutral, use them to match headlines across languages. Output ONLY JSON {"groups":[[3,17,40],[5,9]]}: each group holds the ids of headlines that report the same concrete event (the same incident, decision or announcement), including follow-ups, updated figures and reactions to it, whatever the language. Headlines that only share a topic, place or person are NOT the same event. List only groups of 2 or more ids; every id at most once."""

proc clusterCandidates*(stories: seq[Story], config: AiCfg, now: int64): seq[int] =
  ## The rows of the next merge request: visible stories of the last two days that share two keywords (by word) (fewer can
  ## never pass the guard in `applyClusters`), at least one of them not compared yet. Empty when nothing is left.
  var view: seq[int32]
  for i, s in stories:                                   # newest-first
    if now - s.t > MergeSecs: break
    if s.aiDone and s.lead == 0 and s.kw.len > 0 and not hiddenByAi(s, config, now): view.add int32(i)
  foldDuplicates(stories, view, false)
  var blocks = initOrderedTable[string, seq[int]]()     # word pair -> rows
  for v in view:
    let keywords = keywordTokens(stories[v])
    var pairs: seq[string]                               # one word each from two different keywords
    for a in 0 ..< keywords.len:
      for b in a + 1 ..< keywords.len:
        for x in keywords[a]:
          for y in keywords[b]:
            let pair = if x < y: x & "+" & y else: y & "+" & x
            if x != y and pair notin pairs: pairs.add pair
    for pair in pairs: blocks.mgetOrPut(pair, @[]).add v.int
  var order: seq[tuple[fresh: int, word: string]]
  for word, rows in blocks:
    let fresh = rows.countIt(not stories[it].clustered)
    if rows.len >= 2 and fresh > 0: order.add (fresh, word)
  order.sort(proc(a, b: tuple[fresh: int, word: string]): int = cmp(b.fresh, a.fresh))
  var picked = initHashSet[int]()
  for (_, word) in order:
    if ClusterSize - picked.len < 2: break
    let rows = blocks[word].filterIt(it notin picked)
    var fresh = rows.filterIt(not stories[it].clustered)
    if fresh.len == 0: continue
    let old = rows.filterIt(stories[it].clustered)
    fresh.setLen min(fresh.len, min(ClusterFresh, ClusterSize - picked.len))
    let take = fresh & old[0 ..< min(old.len, ClusterSize - picked.len - fresh.len)]
    if take.len < 2 and blocks[word].len == take.len: continue
    for i in take:                                       # block by block: related lines stand together
      picked.incl i
      result.add i

proc clusterLine*(s: Story): string =
  ## One merge input line: the English keywords (language-neutral) and the AI headline, else the raw title.
  let headline = if s.hero.len > 0: s.hero else: s.title
  (s.kw & "|" & clip(headline, MaxKnownTitleChars).replace("|", "/")).replace("\n", " ")

proc applyClusters*(stories: var seq[Story], indices: seq[int], outcome: AiOutcome) =
  ## `indices[i]` is the story of batch id i+1 (-1 if it vanished). The model mixes up ids now and then, so two
  ## stories are only merged when they also share `MergeKeywords`. The best rated one stays as the lead.
  if not outcome.ok: return
  for group in outcome.groups:
    var heads: seq[seq[int]]
    for id in group:
      if id < 1 or id > indices.len: continue
      let i = indices[id - 1]
      if i < 0 or stories[i].lead != 0: continue
      var joined = false
      for head in heads.mitems:
        if i notin head and sharedKeywords(keywordTokens(stories[i]), keywordTokens(stories[head[0]])) >= MergeKeywords:
          head.add i
          joined = true
          break
      if not joined: heads.add @[i]
    for members in heads:
      var best = members[0]
      for i in members:
        if stories[i].score > stories[best].score: best = i
      let leadId = stories[best].id
      for i in members:
        if i == best: continue
        let old = stories[i].id
        for s in stories.mitems:
          if s.lead == old: s.lead = leadId            # its own followers move along
        stories[i].lead = leadId
  for i in indices:
    if i >= 0: stories[i].clustered = true

proc parseClusterResponse*(body: string): AiOutcome =
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      let message = if root["error"].kind == JObject: root["error"]{"message"}.getStr("API error") else: "API error"
      return AiOutcome(ok: false, error: message.splitLines()[0])
    let reply = replyText(root)
    if reply.refused: return AiOutcome(ok: false, error: "refused")
    let groups = parseJson(unwrapJson(reply.text)){"groups"}
    if groups == nil or groups.kind != JArray: return AiOutcome(ok: false, error: "no groups in answer")
    result.ok = true
    for group in groups:
      if group.kind == JArray: result.groups.add group.elems.mapIt(it.getInt(0))
    readUsage(root, result)
  except CatchableError as err:
    result = AiOutcome(ok: false, error: "bad response: " & err.msg.splitLines()[0])

proc buildClusterBody*(items: seq[AiItem], config: AiCfg): string =
  var lines = ""
  for item in items: lines.add $item.id & "|" & item.title & "\n"
  if config.api == "anthropic":
    return $(%*{"model": config.model, "max_tokens": config.maxTokens, "temperature": 0,
                "system": ClusterPrompt, "messages": [{"role": "user", "content": lines}]})
  var body = %*{"model": config.model, "temperature": 0, "max_tokens": config.maxTokens,
                "messages": [{"role": "system", "content": ClusterPrompt}, {"role": "user", "content": lines}]}
  if config.jsonMode != "none": body["response_format"] = %*{"type": "json_object"}
  $body

proc clusterBatch*(config: AiCfg, items: seq[AiItem]): AiOutcome =
  ## One HTTPS request of the merge step. Never raises.
  if not config.enabled or aiProblem(config).len > 0: return AiOutcome(ok: false, error: aiProblem(config))
  try:
    let (bearer, headers) = requestHeaders(config, effectiveKey(config))
    let response = httpPostJson(endpointUrl(config), bearer, buildClusterBody(items, config),
                                false, config.timeoutSec * 1000, headers)
    if response.err.len > 0: return AiOutcome(ok: false, error: response.err)
    if response.status != 200 and response.body.len == 0: return AiOutcome(ok: false, error: "HTTP " & $response.status)
    result = parseClusterResponse(response.body)
  except CatchableError as err:
    result = AiOutcome(ok: false, error: err.msg.splitLines()[0])
