## AI rating of headlines (OpenAI Chat Completions or any compatible endpoint), ported from newsboard.
## All new stories of a refresh go out in ONE request, each reduced to `id|source code|age|title|snippet`;
## the model answers with strict JSON: category, importance 1-10, one-line summary, a `story_ref` that
## clusters the same event, a neutral headline, timeless flag and content type.
##
## Everything except `rateBatch` is pure and unit-tested without network. Any failure (no key, transport,
## HTTP, refusal, malformed JSON) is reported as `ok = false`; the stories keep their local ranking.
import std/[json, strutils, sequtils, tables, sets, math, os]
from std/unicode import toLower
from regex import Regex2, re2, contains, RegexError
import types, http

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
    promptTokens*, cachedTokens*, completionTokens*: int

proc defaultAiCfg*(): AiCfg =
  ## No provider is built in: url, model and key come from feeds.txt (`@aiurl`, `@aimodel`, `@aikey` / `@aikeyenv`).
  AiCfg(enabled: false, api: "openai", jsonMode: "schema", maxTokens: 4096, lang: "English",
        maxBatch: 40, timeoutSec: 60, snippetChars: 200, maxAgeHours: 36, minScore: 0,
        excluded: @[], keywords: true)

proc effectiveKey*(c: AiCfg): string =
  if c.apiKey.len > 0: c.apiKey
  elif c.keyEnv.len > 0: getEnv(c.keyEnv)
  else: ""

proc aiProblem*(c: AiCfg): string =
  ## What is missing before a request can go out ("" = nothing).
  if c.baseUrl.strip.len == 0: "no url"
  elif c.model.strip.len == 0: "no model"
  elif effectiveKey(c).len == 0: "no key"
  else: ""

proc aiAvailable*(c: AiCfg): bool = c.enabled and aiProblem(c).len == 0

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

proc isRegexEntry*(e: string): bool = e.len >= 3 and e[0] == '/' and e[^1] == '/'

proc validIgnore*(e: string): string =
  ## "" = fine, else why the `/regex/` entry does not compile (plain words are always fine).
  if not e.isRegexEntry: return ""
  try: discard re2("(?i)" & e[1 .. ^2])
  except RegexError as x: return x.msg

proc isExcluded*(title: string, excluded: openArray[string]): bool =
  ## Entries are lowercase words (substring of the lowercased title) or `/regex/` (case-insensitive, on the title).
  if excluded.len == 0: return false
  let t = title.toLower
  for e in excluded:
    if e.len == 0: continue
    if e.isRegexEntry:
      if e notin ignoreRx:
        try: ignoreRx[e] = re2("(?i)" & e[1 .. ^2])
        except RegexError: continue
      if title.contains(ignoreRx[e]): return true
    elif e in t: return true

# ---------------------------------------------------------------- prompt
proc ageLabel*(secs: int64): string =
  if secs < 0: "just now"
  elif secs < 3600: $max(secs div 60, 1) & " min ago"
  elif secs < 86400: $(secs div 3600) & " h ago"
  else:
    let d = secs div 86400
    $d & (if d == 1: " day ago" else: " days ago")

proc toAiItems*(stories: seq[Story], idx: seq[int], feedNames: seq[string], now: int64,
                snippetChars: int): seq[AiItem] =
  ## `feedNames[f]` is the name of feed `f`.
  for pos, si in idx:
    let s = stories[si]
    result.add AiItem(id: pos + 1, source: feedNames[s.feed].replace("|", "/"),
                      age: ageLabel(now - s.t),
                      title: clip(s.title, MaxTitleChars).replace("|", "/"),
                      snippet: (if snippetChars > 0: clip(s.summary, snippetChars).replace("|", "/") else: ""))

proc words(s: string): HashSet[string] =
  var cur = ""
  for ch in s.toLowerAscii:
    if ch in {'a' .. 'z', '0' .. '9'} or ch.ord > 127: cur.add ch
    else:
      if cur.len >= 4: result.incl cur
      cur.setLen 0
  if cur.len >= 4: result.incl cur

proc contentWords(s: Story): HashSet[string] =
  let sw = words(s.summary)
  result = words(s.title)
  var n = 0
  for w in sw:
    if n >= 30: break
    result.incl w
    inc n
  for w in words(s.kw): result.incl w

proc plausiblySameStory*(a, b: HashSet[string]): bool =
  ## At least 3 shared words or 12 % overlap -- generous on purpose, the model makes the real call.
  if a.len == 0 or b.len == 0: return false
  let shared = card(a * b)
  shared >= 3 or shared.float / (a.len + b.len - shared).float >= 0.12

proc eligibleForAi*(s: Story, c: AiCfg, now: int64): bool =
  c.maxAgeHours <= 0 or now - s.t <= c.maxAgeHours.int64 * 3600

proc pendingForAi*(stories: seq[Story], c: AiCfg, now: int64): seq[int] =
  ## Indices still worth sending (stories are kept newest-first): unrated, not out of retries, not folded,
  ## not too old, not excluded; advertising is rated locally by `markJunk` first. Capped at maxBatch.
  for i, s in stories:
    if result.len >= c.maxBatch: break
    if c.maxAgeHours > 0 and now - s.t > c.maxAgeHours.int64 * 3600: break   # newest-first: the rest is older
    if not s.aiDone and s.aiTries < MaxAiTries.uint8 and s.lead == 0 and eligibleForAi(s, c, now) and
       not isExcluded(s.title, c.excluded):
      result.add i

proc markJunk*(stories: var seq[Story], c: AiCfg, now: int64): int =
  ## Advertising never costs a token: rated sponsored / score 1 locally. Returns how many were marked.
  for s in stories.mitems:
    if c.maxAgeHours > 0 and now - s.t > c.maxAgeHours.int64 * 3600: break
    if not s.aiDone and isAdvertising(s.title, s.summary):
      s.aiDone = true
      s.score = 100
      s.ctype = CtSponsored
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
      let cw = contentWords(cand)
      if not newWords.anyIt(plausiblySameStory(cw, it)): continue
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
  for p in raw.split({',', ';'}):
    let w = p.strip.toLowerAscii
    if w.len > 0 and w.len <= 24 and w notin parts: parts.add w
    if parts.len >= 4: break
  parts.join(", ")

proc systemPrompt*(lang: string, textLang = "", keywords = true): string =
  ## Static text (languages and the keywords switch are the only variables) so the provider can cache the longest prefix.
  ## Category in `lang`; summary and headline in `textLang`, or in the language of each story's title when empty.
  let tl = if textLang.len > 0: textLang else: "the language of the story's title (German title: German, English title: English, ...)"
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
  .replace("{tlang}", tl).replace("{lang}", lang)

proc buildRequestBody*(items: seq[AiItem], categories: seq[string], c: AiCfg,
                       known: seq[AiItem] = @[], timeLine = ""): string =
  let cats = categories.filterIt(it.len > 0)
  let interest = clip(c.interests.replace('\n', ' ').replace('\r', ' '), MaxInterestChars)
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
  if c.keywords:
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
  if c.api == "anthropic":
    return $(%*{
      "model": c.model,
      "max_tokens": c.maxTokens,
      "temperature": 0,
      "system": systemPrompt(c.lang, c.textLang, c.keywords),
      "messages": [{"role": "user", "content": user}]})
  var body = %*{
    "model": c.model,
    "temperature": 0,
    "messages": [
      {"role": "system", "content": systemPrompt(c.lang, c.textLang, c.keywords)},
      {"role": "user", "content": user}]}
  case c.jsonMode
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

proc parseAiResponse*(body: string, validIds: seq[int], categories: seq[string],
                      knownIds: seq[int] = @[]): AiOutcome =
  ## Entries with unknown ids are dropped, scores clamped to 1..10. Fails (ok=false) when no usable rating results.
  let known = categories.filterIt(it.len > 0)
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      let m = if root["error"].kind == JObject and root["error"].hasKey("message"): root["error"]["message"].getStr()
              else: "API error"
      return AiOutcome(ok: false, error: m.splitLines()[0])
    var rawText = ""
    if root.hasKey("content") and root["content"].kind == JArray:    # anthropic messages
      for part in root["content"].elems:
        if part{"type"}.getStr() == "text": rawText.add part{"text"}.getStr()
      if root{"stop_reason"}.getStr() == "refusal":
        return AiOutcome(ok: false, error: "refused")
    else:                                                            # openai chat completions
      let message = root["choices"][0]["message"]
      if message.hasKey("refusal") and message["refusal"].kind == JString and message["refusal"].str.len > 0:
        return AiOutcome(ok: false, error: "refused")
      rawText = message["content"].getStr()
    let contentText = unwrapJson(rawText)
    var entries: seq[JsonNode]
    try:
      let content = parseJson(contentText)
      if content.kind == JObject and content.hasKey("items") and content["items"].kind == JArray:
        entries = content["items"].elems
    except JsonParsingError:
      entries = salvageItems(contentText)
    for e in entries:
      if e.kind != JObject or not e.hasKey("i") or e["i"].kind != JInt: continue
      if not e.hasKey("s") or e["s"].kind notin {JInt, JFloat}: continue
      let id = e["i"].getInt()
      if id notin validIds: continue
      var storyRef = e{"r"}.getInt(0)
      if storyRef != id and storyRef notin validIds and storyRef notin knownIds: storyRef = 0
      let rawType = e{"k"}.getStr()
      let ct = ContentTypes.find(rawType)
      result.ratings.add AiRating(id: id, category: cleanCategory(e{"c"}.getStr(), known),
                                  score: round(clamp(e["s"].getFloat(), 1.0, 10.0) * 100.0) / 100.0,   # two decimals
                                  summary: e{"u"}.getStr().strip(), storyRef: storyRef,
                                  headline: clip(e{"h"}.getStr(), MaxHeadlineChars),
                                  keywords: cleanKeywords(e{"w"}.getStr()),
                                  timeless: e{"t"}.getBool(false),
                                  contentType: (if ct >= 0: ct.uint8 else: CtStandard))
    result.ok = result.ratings.len > 0
    if not result.ok: result.error = "no usable ratings"
    if root.hasKey("usage") and root["usage"].kind == JObject:
      let u = root["usage"]
      if u.hasKey("input_tokens"):                  # anthropic: cached reads / writes are reported separately
        result.cachedTokens = u{"cache_read_input_tokens"}.getInt(0)
        result.promptTokens = u["input_tokens"].getInt(0) + result.cachedTokens + u{"cache_creation_input_tokens"}.getInt(0)
        result.completionTokens = u{"output_tokens"}.getInt(0)
      else:
        result.promptTokens = u{"prompt_tokens"}.getInt(0)
        result.completionTokens = u{"completion_tokens"}.getInt(0)
        result.cachedTokens = u{"prompt_tokens_details"}{"cached_tokens"}.getInt(0)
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
    for r in outcome.ratings:
      let si = storyIdx(r.id)
      if si < 0 or r.id > indices.len: continue
      let s = addr stories[si]
      s.aiDone = true
      s.score = uint16(round(r.score * 100.0))
      s.aiSum = r.summary
      s.cat = r.category
      s.hero = r.headline
      s.kw = r.keywords
      s.timeless = r.timeless
      s.ctype = r.contentType
      rated[r.id - 1] = true
    for r in outcome.ratings:
      let si = storyIdx(r.id)
      if si < 0 or r.id > indices.len or r.storyRef == 0 or r.storyRef == r.id: continue
      let ti = storyIdx(r.storyRef)
      if ti < 0 or ti == si: continue
      var lead = ti                                   # a lead that was itself folded: use its lead
      if stories[lead].lead != 0:
        for k in 0 ..< stories.len:
          if stories[k].id == stories[lead].lead:
            lead = k
            break
      if lead == si: continue
      let leadId = stories[lead].id
      for k in 0 ..< stories.len:                     # the story's own followers follow it to the new lead
        if k != si and stories[k].lead == stories[si].id: stories[k].lead = leadId
      stories[si].lead = leadId
  for slot, idx in indices:
    if idx >= 0 and not rated[slot]: inc stories[idx].aiTries

proc endpointUrl*(c: AiCfg): string =
  ## The request URL: the base URL plus /chat/completions (openai style) or /messages (anthropic style);
  ## a base URL that already ends with that path is used as it is.
  let base = c.baseUrl.strip().strip(chars = {'/'})
  let path = if c.api == "anthropic": "/messages" else: "/chat/completions"
  if base.endsWith(path): base else: base & path

proc requestHeaders*(c: AiCfg, key: string): tuple[bearer: string, headers: seq[(string, string)]] =
  ## Authentication per API style. The key "none" sends no credentials (local servers).
  let useKey = key.toLowerAscii != "none"
  if c.api == "anthropic":
    if useKey: result.headers.add ("x-api-key", key)
    result.headers.add ("anthropic-version", "2023-06-01")
  elif useKey:
    result.bearer = key
  result.headers.add c.headers

proc rateBatch*(c: AiCfg, items: seq[AiItem], categories: seq[string], known: seq[AiItem] = @[],
                timeLine = ""): AiOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread (everything comes in by value).
  if items.len == 0: return AiOutcome(ok: false, error: "nothing to rate")
  let key = effectiveKey(c)
  if not c.enabled or aiProblem(c).len > 0: return AiOutcome(ok: false, error: aiProblem(c))
  try:
    let (bearer, headers) = requestHeaders(c, key)
    let r = httpPostJson(endpointUrl(c), bearer, buildRequestBody(items, categories, c, known, timeLine),
                         false, c.timeoutSec * 1000, headers)
    if r.err.len > 0: return AiOutcome(ok: false, error: r.err)
    if r.status != 200 and r.body.len == 0: return AiOutcome(ok: false, error: "HTTP " & $r.status)
    result = parseAiResponse(r.body, items.mapIt(it.id), categories, known.mapIt(it.id))
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $r.status
  except CatchableError as err:
    result = AiOutcome(ok: false, error: err.msg.splitLines()[0])

# ---------------------------------------------------------------- ranking
proc timeAdjust(age: int64, timeless: bool): float =
  ## Freshness: +1 for a brand-new story fading linearly to 0 at 6 h; no change up to 24 h; then fading linearly to -2 at
  ## 48 h (not for timeless stories). Continuous, so stories of the same AI score still rank apart.
  if age < 6 * 3600: 1.0 - age.float / (6 * 3600).float
  elif age > 24 * 3600 and not timeless: -2.0 * min(1.0, (age - 24 * 3600).float / (24 * 3600).float)
  else: 0.0

proc heuristicScore(mentions: int, age: int64): float =
  let fresh = clamp(1.0 - age.float / (36 * 3600).float, 0.25, 1.0)
  clamp(UnratedBase * (1.0 + 0.5 * float(max(1, mentions) - 1)) * fresh, 1.0, HeuristicMax.float)

proc aiScore*(s: Story): float =
  ## The stored AI score as a number (kept in hundredths, two decimals); 0 = not rated.
  s.score.float / 100.0

proc effScore*(s: Story, now: int64): float =
  ## Fine-grained ranking value (many decimals, at least 1, no upper clamp so top stories keep their order):
  ## AI score + bonuses (cross-source up to +2, freshness up to +1, breaking/analysis +1; together at most +2, so
  ## stacked bonuses cannot inflate ratings) + the full staleness penalty. Unrated: a local heuristic from coverage and
  ## age, capped at 7 so it stays below confident AI ratings. The interface shows `effInt`; sorting uses this value.
  let age = max(0'i64, now - s.t)
  if not s.aiDone or s.score == 0:
    return heuristicScore(s.cover.int, age)
  let fresh = timeAdjust(age, s.timeless)
  var bonus = float(min(max(1, s.cover.int) - 1, 2)) + max(0.0, fresh)
  if s.ctype in {CtBreaking, CtAnalysis}: bonus += 1.0
  var e = max(1.0, aiScore(s) + min(bonus, MaxBonus) + min(0.0, fresh))
  if s.ctype == CtRoundup: e = min(e, 5.0)
  e

proc effInt*(s: Story, now: int64): int =
  ## What the interface shows: the ranking value as a whole number 1..10.
  clamp(int(round(effScore(s, now))), 1, 10)

proc hiddenByAi*(s: Story, c: AiCfg, now: int64): bool =
  ## Sponsored and excluded stories, and rated stories below the minimum score, drop out of the list.
  if isExcluded(s.title, c.excluded): return true
  if not s.aiDone: return false
  if s.cat.len > 0 and isExcluded(s.cat, c.excluded): return true   # ignore also matches the AI category
  if s.ctype == CtSponsored: return true
  c.minScore > 0 and effInt(s, now) < c.minScore
