## Token-efficient AI rating of NEW articles (OpenAI Chat Completions or any
## compatible endpoint). All new articles of a refresh go out in ONE request,
## each reduced to `id|source|age|title|snippet`; the model answers with strict
## structured JSON: category, importance_score (1-10), a one-line summary, a
## `story_ref` that clusters articles about the same event (also against
## recently rated ones sent as context), a neutral `headline` for important
## stories and optionally a short `reasoning`.
##
## Everything except `rateBatch` is pure (prompt building, response parsing,
## merging) and unit-tested without network. Any failure -- no key, transport
## error, HTTP error, refusal, malformed JSON -- is reported as `ok = false`
## and the caller simply keeps the raw RSS data (see applyRatings).

import std/[json, strutils, sequtils, times, tables, sets, math]
import ../model, ../config, ../dedup
import ../fetcher/winhttp

const
  MaxSnippetChars* = 200
  MaxTitleChars*   = 200
  MaxAiTries*      = 2      # failed attempts per article before it stays raw for good
  KnownIdBase*     = 1000   # ids of already-rated context articles start above this
  MaxKnown*        = 12     # at most this many related, recently rated stories are sent as clustering context
  SummaryMinScore* = 6      # the one-line summary is only requested from this score on (rows show titles only)
  KnownMaxAgeSecs* = 24 * 3600
  MaxKnownTitleChars* = 80
  MaxHeadlineChars* = 140
  MaxReasoningChars* = 200

type
  AiItem* = object
    id*: int                # position within the batch, echoed back by the model
    source*, age*, title*, snippet*: string

  AiRating* = object
    id*: int
    category*: string
    score*: int             # clamped to 1..10
    summary*: string
    storyRef*: int          # id of the lead article of the same story (own id / 0 = alone)
    headline*, reasoning*: string
    contentType*: string    # one of ContentTypes
    timeless*: bool         # exclusive interview / deep analysis: its value does not expire with the day

  AiOutcome* = object
    ok*: bool
    error*: string
    ratings*: seq[AiRating]
    usage*: TokenUsage

proc clip*(text: string, maxChars: int): string =
  ## Cuts to at most `maxChars` bytes without splitting a UTF-8 sequence. Prefers to end on a
  ## complete sentence, else on a word boundary (each only if that costs at most a fifth of the
  ## budget); a cut text gets "...", a text ending on a full sentence does not.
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

proc ageLabel*(articleTime, now: Time): string =
  ## Age of an article for the prompt: "vor 20 Min", "vor 3 Std", "vor 2 Tagen", else "unbekannt".
  if articleTime.toUnix() <= 0: return "unbekannt"
  let ageSeconds = (now - articleTime).inSeconds
  if ageSeconds < 0: "gerade eben"
  elif ageSeconds < 3600: "vor " & $max(ageSeconds div 60, 1) & " Min"
  elif ageSeconds < 86400: "vor " & $(ageSeconds div 3600) & " Std"
  else:
    let days = ageSeconds div 86400
    "vor " & $days & (if days == 1: " Tag" else: " Tagen")

proc toAiItems*(articles: seq[Headline], now: Time = getTime(),
                snippetChars: int = MaxSnippetChars): seq[AiItem] =
  for position, article in articles:
    result.add(AiItem(id: position + 1, source: article.feedTitle.replace("|", "/"),
                      age: ageLabel(article.displayTime(), now),
                      title: clip(article.title, MaxTitleChars).replace("|", "/"),
                      snippet: (if snippetChars > 0: clip(article.summary, snippetChars).replace("|", "/") else: "")))

proc contentWords(headline: Headline): HashSet[string] =
  ## Normalised words of the title and the first teaser words: the cheap local similarity signal.
  let summaryWords = normalizedWords(headline.summary)
  toHashSet(normalizedWords(headline.title) & summaryWords[0 ..< min(summaryWords.len, 30)])

proc plausiblySameStory*(firstWords, secondWords: HashSet[string]): bool =
  ## Share at least 3 words or 12 % of all words -- generous on purpose, the AI makes the real call;
  ## this only decides whether an old story is worth showing it at all.
  if firstWords.len == 0 or secondWords.len == 0: return false
  let shared = card(firstWords * secondWords)
  shared >= 3 or shared.float / (firstWords.len + secondWords.len - shared).float >= 0.12

proc knownContext*(board: seq[Headline], excludeIdx: seq[int], newItems: seq[Headline] = @[],
                   now: Time = getTime()): tuple[items: seq[AiItem], indices: seq[int]] =
  ## Recently rated story leads (newest first, `board` is kept newest-first) sent as context so a
  ## new article about the same event can attach to them. With `newItems` only the ones that look
  ## related to at least one new article are sent (saves input tokens on every request); without
  ## it all recent leads qualify. Ids are KnownIdBase + 1 + position; `indices[position]` is the
  ## board index.
  var newWords: seq[HashSet[string]]
  for newItem in newItems: newWords.add(contentWords(newItem))
  for boardIndex, candidate in board:
    if result.items.len >= MaxKnown: break
    if boardIndex in excludeIdx or not candidate.aiDone or candidate.clusterOf.len > 0 or candidate.contentType == "sponsored": continue
    if (now - candidate.displayTime()).inSeconds > KnownMaxAgeSecs: continue
    if newItems.len > 0:
      let candidateWords = contentWords(candidate)
      if not newWords.anyIt(plausiblySameStory(candidateWords, it)): continue
    result.items.add(AiItem(id: KnownIdBase + 1 + result.items.len, source: candidate.feedTitle.replace("|", "/"),
                            age: ageLabel(candidate.displayTime(), now),
                            title: clip(candidate.title, MaxKnownTitleChars).replace("|", "/")))
    result.indices.add(boardIndex)

proc sourceCodes*(items, known: seq[AiItem]): tuple[codes: Table[string, string], legend: string] =
  ## Short codes (S1, S2, ...) for the source names in a request, in order of
  ## first appearance, plus the legend line. Saves the repeated long names in
  ## every item line. Unnamed sources share the code "S0".
  var parts: seq[string]
  result.codes = initTable[string, string]()
  for item in items & known:
    if item.source.len > 0 and not result.codes.hasKey(item.source):
      let code = "S" & $(result.codes.len + 1)
      result.codes[item.source] = code
      parts.add(code & "=" & item.source)
  result.legend = if parts.len > 0: "Quellen: " & parts.join(", ") & "\n" else: ""

proc cleanCategory*(raw: string, known: seq[string] = @[]): string =
  ## A category name from the model: single line, at most MaxCategoryChars, empty -> FallbackCategory;
  ## a name that matches a known one (case-insensitive) takes the known spelling.
  let single = raw.splitWhitespace().join(" ")
  let clipped = if single.len > MaxCategoryChars: clip(single, MaxCategoryChars).strip(chars = {'.', ' '}) else: single
  if clipped.len == 0: return FallbackCategory
  for name in known:
    if sameCategory(name, clipped): return name
  clipped

const
  MaxInterestChars* = 600
  MinClicksForStats* = 5     # fewer clicks than this are noise, not sent
  MaxStatEntries*   = 6      # top categories / sources listed in the prompt

const CalibrationExamples* = """Kalibrierungsbeispiele (feste Referenz):
| Titel | Alter | s |
|---|---|---|
| Schweres Erdbeben erschuettert Grossstadt, hunderte Tote befuerchtet | 1 Std | 10 |
| Bundestag beschliesst Gesetz mit spuerbaren Folgen fuer Millionen Haushalte | 3 Std | 7 |
| Studie: Branche erwartet leicht steigende Umsaetze im naechsten Jahr | 5 Std | 5 |
| Hersteller veroeffentlicht Software-Update mit neuen Funktionen | 2 Std | 3 |
| Heimatverein feiert 50-jaehriges Bestehen | 4 Std | 1 |"""

const
  SystemPromptHead = """Redakteur: priorisiert Nachrichten-Schlagzeilen. Eingabe je Zeile: id|Quellencode|Alter|Titel|Teaser (Codes siehe "Quellen:"). Ausgabe NUR JSON, je zu bewertender id genau ein Eintrag, bekannte Meldungen (ids > 1000) nicht bewerten:
{"items":[{"i":1,"c":"Kategorie","s":7,"u":"","r":0,"h":"","t":false,"k":"standard"}]}

| Feld | Regel |
|---|---|
| i | id der Zeile |
| c | category: Kurzname des Themenfelds (1-2 deutsche Woerter). Zeile "Bevorzugt" zuerst beachten, dann die uebrigen "Kategorien" wiederverwenden; nur wenn keine passt und weniger als 8 Kategorien existieren, eine neue anlegen, sonst "Sonstiges" |
| s | importance_score 1..10. 9-10 Krisen, Katastrophen, Eilmeldungen, akute Gefahr, sehr breite Wirkung; 7-8 ueberregional bedeutsam (Politik, Wirtschaft, Gesetze mit spuerbaren Folgen); 4-6 relevante Routine, Hintergrund, Analysen; 1-3 Lokales, Boulevard, Werbung, Meinung ohne Neuigkeitswert. Ganze Skala nutzen, die meisten liegen bei 3-6 |
| u | one_line_summary: deutscher Satz, max. 120 Zeichen, ohne den Titel zu wiederholen; NUR wenn s >= 6, sonst "" |
| r | story_ref: betreffen mehrere Zeilen dasselbe konkrete Ereignis (nicht nur Thema), auch gegen bekannte Meldungen, bei jeder die id der informativsten (bekannte hat Vorrang, wenn sie das Ereignis abdeckt); sonst eigene id |
| h | headline: neutrale deutsche Ueberschrift, max. 90 Zeichen, kein Clickbait, keine Wertung; NUR wenn s >= 7 oder r != i, sonst "" |
| t | timeless: true NUR bei herausragendem Exklusiv-Interview oder umfassender Tiefenanalyse, deren Wert nicht mit dem Tag verfaellt |
| k | content_type: breaking (echte Eilmeldung, Erstbericht) / analysis (technische Analyse, Tiefenanalyse mit eigener Recherche) / roundup (Linkschleuder, woechentlicher Rueckblick, Podcast-Episode ohne eigene neue Meldung) / sponsored (Werbung, gesponserter Beitrag, Produktwerbung, Gewinnspiel) / standard (Rest, im Zweifel) |"""
  SystemPromptReasoning = """| w | reasoning: ein deutscher Satz, max. 100 Zeichen, warum dieser Score |"""
  SystemPromptTail = """| Regel | Wirkung |
|---|---|
| Alter | s bewertet die Wichtigkeit unabhaengig vom Alter (die App rechnet die Aktualitaet selbst ein: Bonus < 6 Std, Abzug > 24 Std); "Zeit" dient nur dem Einordnen von Zeitangaben im Titel |
| Abzug | s -2 (min. 1) bei reinen Meinungsstuecken (Kommentar, Kolumne, Gastbeitrag), reisserischem Clickbait (Superlative, zurueckgehaltene Pointe, Frage als Schlagzeile), Meldungen ohne Substanz (bekannte Fakten ohne Neuigkeit, leere Teaser); zusaetzlich zu den Baendern, schliesst Interessen-/Klick-Aufschlaege nicht aus, s bleibt in 1..10 |
| Klicks | Kategorien/Quellen mit vielen Klicks (juengere zaehlen mehr): s hoechstens +1-2, nie abwerten |
| Interessen | passende Meldungen hoeher bewerten, andere nach den allgemeinen Kriterien, nicht abwerten |
| Boost / Suppress | aus dem Leserverhalten gelernte Themen: passend s +1-2 bzw. -1-2 (s bleibt in 1..10), sonst unveraendert |"""

proc systemPrompt*(reasoning: bool): string =
  ## Field table, optional reasoning row, rule table, calibration table. A triple-quoted Nim string
  ## drops its first newline, so the separators between the parts are explicit here.
  SystemPromptHead & "\n" & (if reasoning: SystemPromptReasoning & "\n" else: "") & "\n" &
    SystemPromptTail & "\n\n" & CalibrationExamples

proc buildRequestBody*(items: seq[AiItem], categories: seq[string], model: string,
                       interests: string = "", clicks: ClickStats = ClickStats(),
                       known: seq[AiItem] = @[], reasoning: bool = false,
                       now: Time = getTime(), topics: TopicHints = TopicHints(),
                       preferred: seq[string] = @[]): string =
  let cats = categories.filterIt(it.len > 0)
  const weekdays = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"]
  let local = now.local()
  let nowLine = "Zeit: " & local.format("yyyy-MM-dd HH:mm") & " " & weekdays[ord(local.weekday)] & "\n"
  let interest = clip(interests.replace('\n', ' ').replace('\r', ' '), MaxInterestChars)
  let interestLine = if interest.len > 0: "Interessen: " & interest & "\n" else: ""
  let topicLines = if topics.boost.len + topics.suppress.len == 0: "" else:
                     "Boost: [" & topics.boost.join(", ") & "] Suppress: [" & topics.suppress.join(", ") & "]\n"
  var clickLine = ""
  if clicks.total >= MinClicksForStats:
    proc formatStats(entries: seq[tuple[name: string, n: float]]): string =
      entries[0 ..< min(entries.len, MaxStatEntries)].mapIt(it.name.replace("|", "/") & " " & formatFloat(it.n, ffDecimal, 1)).join(", ")
    var parts: seq[string]
    if clicks.categories.len > 0: parts.add("Kategorien[" & formatStats(clicks.categories) & "]")
    if clicks.sources.len > 0: parts.add("Quellen[" & formatStats(clicks.sources) & "]")
    if parts.len > 0:
      clickLine = "Klicks: " & $clicks.total & " " & parts.join(" ") & "\n"
  let (codes, legend) = sourceCodes(items, known)
  template code(source: string): string = codes.getOrDefault(source, "S0")
  var lines = ""
  for item in items:
    lines.add($item.id & "|" & code(item.source) & "|" & (if item.age.len > 0: item.age else: "unbekannt") & "|" &
              item.title & "|" & item.snippet & "\n")
  var knownBlock = ""
  if known.len > 0:
    knownBlock = "Bekannt (nur story_ref):\n"
    for knownItem in known:
      knownBlock.add($knownItem.id & "|" & code(knownItem.source) & "|" & (if knownItem.age.len > 0: knownItem.age else: "unbekannt") & "|" & knownItem.title & "\n")
  # Short property names: the model repeats them for every item, and output tokens are the
  # expensive ones (the field table and the one-line example in the system prompt explain them).
  var itemProps = %*{
    "i": {"type": "integer"},
    "c": {"type": "string"},
    "s": {"type": "integer"},
    "u": {"type": "string"},
    "r": {"type": "integer"},
    "h": {"type": "string"},
    "t": {"type": "boolean"},
    "k": {"type": "string", "enum": ContentTypes}}
  var required = @["i", "c", "s", "u", "r", "h", "t", "k"]
  if reasoning:
    itemProps["w"] = %*{"type": "string"}
    required.add("w")
  let schema = %*{
    "type": "object",
    "properties": {"items": {"type": "array", "items": {
      "type": "object", "properties": itemProps, "required": required,
      "additionalProperties": false}}},
    "required": ["items"],
    "additionalProperties": false}
  $(%*{
    "model": model,
    "temperature": 0,
    "messages": [
      {"role": "system", "content": systemPrompt(reasoning)},
      {"role": "user", "content":
        # static lines first, then the ones that change per request: together with the system
        # prompt and the schema this keeps the longest possible prefix identical between
        # requests, which the API caches at a discount (from 1024 tokens on)
        "Kategorien: [" & cats.join(", ") & "]\n" &
        (if preferred.len > 0: "Bevorzugt: [" & preferred.join(", ") & "]\n" else: "") &
        interestLine & topicLines & nowLine & clickLine &
        legend & knownBlock & "Neu:\n" & lines}],
    "response_format": {"type": "json_schema",
                        "json_schema": {"name": "headline_ratings", "strict": true, "schema": schema}}})

proc parseUsage*(root: JsonNode): TokenUsage =
  ## The API's `usage` block; cached tokens are reported under prompt_tokens_details.
  if root.kind == JObject and root.hasKey("usage") and root["usage"].kind == JObject:
    let usageNode = root["usage"]
    result.promptTokens = usageNode{"prompt_tokens"}.getInt(0)
    result.completionTokens = usageNode{"completion_tokens"}.getInt(0)
    result.cachedTokens = usageNode{"prompt_tokens_details"}{"cached_tokens"}.getInt(0)

proc unwrapJson*(content: string): string =
  ## Models sometimes wrap the answer in a ```json fence or add a sentence around it:
  ## keeps the text from the first `{` to the last `}` (to the end when it was cut off).
  let first = content.find('{')
  if first < 0: return content
  let last = content.rfind('}')
  if last > first: content[first .. last] else: content[first .. ^1]

proc salvageItems*(text: string): seq[JsonNode] =
  ## For an answer that was cut off (token limit) or is otherwise not valid JSON as a whole:
  ## every complete object of the "items" array is parsed on its own, the unfinished tail is dropped.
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
          try: result.add(parseJson(text[objectStart .. pos]))
          except JsonParsingError: discard
          objectStart = -1
    of ']':
      if depth == 0: break
    else: discard

proc parseAiResponse*(body: string, validIds: seq[int], categories: seq[string],
                      knownIds: seq[int] = @[]): AiOutcome =
  ## Parses a chat.completions response. Entries with unknown ids are dropped,
  ## scores clamped to 1..10, unknown categories mapped to FallbackCategory.
  ## Tolerates a ```json fence around the answer and a truncated answer (complete items are kept).
  ## Fails (ok=false) when no usable rating results.
  let known = categories.filterIt(it.len > 0)
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      let errorMessage = if root["error"].kind == JObject and root["error"].hasKey("message"):
                  root["error"]["message"].getStr() else: "API error"
      return AiOutcome(ok: false, error: errorMessage.splitLines()[0])
    let message = root["choices"][0]["message"]
    if message.hasKey("refusal") and message["refusal"].kind == JString and message["refusal"].str.len > 0:
      return AiOutcome(ok: false, error: "refused")
    let contentText = unwrapJson(message["content"].getStr())
    var entries: seq[JsonNode]
    try:
      let content = parseJson(contentText)
      if content.kind == JObject and content.hasKey("items") and content["items"].kind == JArray:
        entries = content["items"].elems
    except JsonParsingError:
      entries = salvageItems(contentText)   # truncated or malformed as a whole: keep the complete items
    for entry in entries:
      # schema check: an object with an integer id and a numeric score, everything else is optional
      if entry.kind != JObject or not entry.hasKey("i") or entry["i"].kind != JInt: continue
      if not entry.hasKey("s") or entry["s"].kind notin {JInt, JFloat}: continue
      let id = entry["i"].getInt()
      if id notin validIds: continue
      let category = cleanCategory(entry{"c"}.getStr(), known)
      let score = clamp(int(round(entry["s"].getFloat())), 1, 10)
      var storyRef = entry{"r"}.getInt(0)
      if storyRef != id and storyRef notin validIds and storyRef notin knownIds: storyRef = 0
      result.ratings.add(AiRating(id: id, category: category, score: score,
                                  summary: entry{"u"}.getStr().strip(),
                                  storyRef: storyRef,
                                  headline: clip(entry{"h"}.getStr(), MaxHeadlineChars),
                                  timeless: entry{"t"}.getBool(false),
                                  contentType: (let rawType = entry{"k"}.getStr(); if rawType in ContentTypes: rawType else: "standard"),
                                  reasoning: clip(entry{"w"}.getStr(), MaxReasoningChars)))
    result.ok = result.ratings.len > 0
    if not result.ok: result.error = "no usable ratings"
    result.usage = parseUsage(root)
  except CatchableError as err:
    result = AiOutcome(ok: false, error: "bad response: " & err.msg.splitLines()[0])

proc applyRatings*(board: var seq[Headline], indices: seq[int], outcome: AiOutcome,
                   knownIdx: seq[int] = @[]) =
  ## `indices[i]` is the board index of batch id i+1 (-1 if that article has
  ## since vanished); `knownIdx[k]` that of context id KnownIdBase+1+k. On
  ## success rated articles get score/summary/category/headline/reasoning and are
  ## clustered by their story_ref; unrated ones in the batch count one failed
  ## try. On failure every article in the batch counts one failed try. Raw RSS
  ## fields are never touched, so the fallback display is always intact.
  var rated = newSeq[bool](indices.len)
  if outcome.ok:
    let byKey = keyIndex(board)
    template leadOf(boardIndex: int): int = leadIndex(board, byKey, boardIndex)
    template boardIdx(id: int): int =
      (if id >= 1 and id <= indices.len: indices[id - 1]
       elif id > KnownIdBase and id - KnownIdBase - 1 < knownIdx.len: knownIdx[id - KnownIdBase - 1]
       else: -1)
    for rating in outcome.ratings:
      let ratedIndex = boardIdx(rating.id)
      if ratedIndex < 0 or rating.id > indices.len: continue
      let article = addr board[ratedIndex]
      article.aiDone = true
      article.score = rating.score
      article.aiSummary = rating.summary
      article.category = rating.category
      article.heroTitle = rating.headline
      article.reasoning = rating.reasoning
      article.timeless = rating.timeless
      article.contentType = rating.contentType
      rated[rating.id - 1] = true
    # clustering pass after all ratings are in, in response order
    for rating in outcome.ratings:
      let ratedIndex = boardIdx(rating.id)
      if ratedIndex < 0 or rating.id > indices.len or rating.storyRef == 0 or rating.storyRef == rating.id: continue
      let targetIndex = boardIdx(rating.storyRef)
      if targetIndex < 0: continue
      let leadBoardIndex = leadOf(targetIndex)
      if leadBoardIndex == ratedIndex or leadOf(ratedIndex) == leadBoardIndex: continue
      let leadKey = headlineKey(board[leadBoardIndex])
      let ratedKey = headlineKey(board[ratedIndex])
      for otherIndex in 0 ..< board.len:             # the rated article's own followers follow it to the new lead
        if otherIndex != ratedIndex and board[otherIndex].clusterOf == ratedKey: board[otherIndex].clusterOf = leadKey
      board[ratedIndex].clusterOf = leadKey
  for slot, idx in indices:
    if idx >= 0 and not rated[slot]: inc board[idx].aiTries

proc eligibleForAi*(headline: Headline, maxAgeHours: int, now: Time = getTime()): bool =
  ## Hard pre-filter: an article older than `maxAgeHours` is not worth a rating token (the
  ## time weighting sinks it anyway). 0 = no limit.
  maxAgeHours <= 0 or (now - headline.displayTime()).inSeconds <= maxAgeHours.int64 * 3600

proc pendingForAi*(board: seq[Headline], maxBatch: int, maxAgeHours: int = 0,
                   now: Time = getTime()): seq[int] =
  ## Board indices still worth sending: unrated, not out of retries, not folded into another
  ## story (clusterOf) and not too old, newest first, capped at maxBatch.
  for boardIndex, headline in board:
    if not headline.aiDone and headline.aiTries < MaxAiTries and headline.clusterOf.len == 0 and eligibleForAi(headline, maxAgeHours, now):
      result.add(boardIndex)
  # board is kept newest-first by the caller; just cap
  if result.len > maxBatch: result.setLen(maxBatch)

proc chatUrl*(baseUrl: string): string =
  baseUrl.strip().strip(chars = {'/'}) & "/chat/completions"

proc rateBatch*(ai: AiSettings, items: seq[AiItem], categories: seq[string],
                clicks: ClickStats = ClickStats(), known: seq[AiItem] = @[],
                topics: TopicHints = TopicHints()): AiOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread.
  if items.len == 0: return AiOutcome(ok: false, error: "nothing to rate")
  let apiKey = effectiveApiKey(ai)
  if not ai.enabled or apiKey.len == 0: return AiOutcome(ok: false, error: "no api key")
  var session: HINTERNET = nil
  try:
    session = openSession()
    let response = httpPostJson(session, chatUrl(ai.baseUrl), ai.timeoutSec * 1000,
                            buildRequestBody(items, categories, ai.model, ai.interests,
                                             if ai.useClicks: clicks else: ClickStats(),
                                             known, ai.reasoning, topics = (if ai.useClicks: topics else: TopicHints()),
                                             preferred = ai.preferredCategories), apiKey)
    if response.statusCode != 200 and response.body.len == 0:
      return AiOutcome(ok: false, error: "HTTP " & $response.statusCode)
    result = parseAiResponse(response.body, items.mapIt(it.id), categories, known.mapIt(it.id))
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $response.statusCode
  except CatchableError as err:
    result = AiOutcome(ok: false, error: err.msg.splitLines()[0])
  finally:
    if session != nil: closeSession(session)
