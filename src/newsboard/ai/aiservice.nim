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

import std/[json, strutils, sequtils, times, tables, sets]
import ../model, ../config, ../dedup
import ../fetcher/winhttp

const
  MaxSnippetChars* = 200
  MaxTitleChars*   = 200
  MaxAiTries*      = 2      # failed attempts per article before it stays raw for good
  FallbackCategory* = "Sonstiges"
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

proc clip*(s: string, maxChars: int): string =
  ## Cuts to at most `maxChars` bytes without splitting a UTF-8 sequence. Prefers to end on a
  ## complete sentence, else on a word boundary (each only if that costs at most a fifth of the
  ## budget); a cut text gets "...", a text ending on a full sentence does not.
  let t = s.strip()
  if t.len <= maxChars: return t
  var cut = maxChars
  while cut > 0 and (t[cut].ord and 0xC0) == 0x80: dec cut
  let floor = maxChars * 4 div 5
  var sentence = -1
  var word = -1
  for i in countdown(cut - 1, floor):
    if i < 0: break
    if t[i] in {'.', '!', '?'} and (i + 1 >= t.len or t[i + 1] == ' '):
      sentence = i + 1
      break
    if word < 0 and t[i] == ' ': word = i
  if sentence > 0: return t[0 ..< sentence]
  if word > 0: cut = word
  t[0 ..< cut].strip() & "..."

proc ageLabel*(t, now: Time): string =
  ## Age of an article for the prompt: "vor 20 Min", "vor 3 Std", "vor 2 Tagen", else "unbekannt".
  if t.toUnix() <= 0: return "unbekannt"
  let secs = (now - t).inSeconds
  if secs < 0: "gerade eben"
  elif secs < 3600: "vor " & $max(secs div 60, 1) & " Min"
  elif secs < 86400: "vor " & $(secs div 3600) & " Std"
  else:
    let days = secs div 86400
    "vor " & $days & (if days == 1: " Tag" else: " Tagen")

proc toAiItems*(articles: seq[Headline], now: Time = getTime(),
                snippetChars: int = MaxSnippetChars): seq[AiItem] =
  for i, h in articles:
    result.add(AiItem(id: i + 1, source: h.feedTitle.replace("|", "/"),
                      age: ageLabel(h.displayTime(), now),
                      title: clip(h.title, MaxTitleChars).replace("|", "/"),
                      snippet: (if snippetChars > 0: clip(h.summary, snippetChars).replace("|", "/") else: "")))

proc contentWords(h: Headline): HashSet[string] =
  ## Normalised words of the title and the first teaser words: the cheap local similarity signal.
  let summaryWords = normalizedWords(h.summary)
  toHashSet(normalizedWords(h.title) & summaryWords[0 ..< min(summaryWords.len, 30)])

proc plausiblySameStory*(a, b: HashSet[string]): bool =
  ## Share at least 3 words or 12 % of all words -- generous on purpose, the AI makes the real call;
  ## this only decides whether an old story is worth showing it at all.
  if a.len == 0 or b.len == 0: return false
  let shared = card(a * b)
  shared >= 3 or shared.float / (a.len + b.len - shared).float >= 0.12

proc knownContext*(board: seq[Headline], excludeIdx: seq[int], newItems: seq[Headline] = @[],
                   now: Time = getTime()): tuple[items: seq[AiItem], indices: seq[int]] =
  ## Recently rated story leads (newest first, `board` is kept newest-first) sent as context so a
  ## new article about the same event can attach to them. With `newItems` only the ones that look
  ## related to at least one new article are sent (saves input tokens on every request); without
  ## it all recent leads qualify. Ids are KnownIdBase + 1 + position; `indices[position]` is the
  ## board index.
  var newWords: seq[HashSet[string]]
  for h in newItems: newWords.add(contentWords(h))
  for i, h in board:
    if result.items.len >= MaxKnown: break
    if i in excludeIdx or not h.aiDone or h.clusterOf.len > 0 or h.contentType == "sponsored": continue
    if (now - h.displayTime()).inSeconds > KnownMaxAgeSecs: continue
    if newItems.len > 0:
      let words = contentWords(h)
      if not newWords.anyIt(plausiblySameStory(words, it)): continue
    result.items.add(AiItem(id: KnownIdBase + 1 + result.items.len, source: h.feedTitle.replace("|", "/"),
                            age: ageLabel(h.displayTime(), now),
                            title: clip(h.title, MaxKnownTitleChars).replace("|", "/")))
    result.indices.add(i)

proc sourceCodes*(items, known: seq[AiItem]): tuple[codes: Table[string, string], legend: string] =
  ## Short codes (S1, S2, ...) for the source names in a request, in order of
  ## first appearance, plus the legend line. Saves the repeated long names in
  ## every item line. Unnamed sources share the code "S0".
  var parts: seq[string]
  result.codes = initTable[string, string]()
  for it in items & known:
    if it.source.len > 0 and not result.codes.hasKey(it.source):
      let code = "S" & $(result.codes.len + 1)
      result.codes[it.source] = code
      parts.add(code & "=" & it.source)
  result.legend = if parts.len > 0: "Quellen: " & parts.join(", ") & "\n" else: ""

proc allowedCategories*(categories: seq[string]): seq[string] =
  result = categories.filterIt(it.len > 0)
  if FallbackCategory notin result: result.add(FallbackCategory)

const
  MaxInterestChars* = 600
  MinClicksForStats* = 5     # fewer clicks than this are noise, not sent
  MaxStatEntries*   = 6      # top categories / sources listed in the prompt

const CalibrationExamples* = """Kalibrierungsbeispiele (feste Referenz, damit Scores ueber alle Laeufe vergleichbar bleiben):
- "Schweres Erdbeben erschuettert Grossstadt, hunderte Tote befuerchtet" (vor 1 Std) -> 10
- "Bundestag beschliesst Gesetz mit spuerbaren Folgen fuer Millionen Haushalte" (vor 3 Std) -> 7
- "Studie: Branche erwartet leicht steigende Umsaetze im naechsten Jahr" (vor 5 Std) -> 5
- "Hersteller veroeffentlicht Software-Update mit neuen Funktionen" (vor 2 Std) -> 3
- "Heimatverein feiert 50-jaehriges Bestehen" (vor 4 Std) -> 1"""

const
  SystemPromptHead = """Du bist Redakteur und priorisierst Nachrichten-Schlagzeilen.
Bewerte jede Zeile unter "Zu bewertende Meldungen" im Format "id|Quellencode|Alter|Titel|Teaser" (die Zeile "Quellen:" loest die Codes auf, z. B. S1=Spiegel) und antworte ausschliesslich im vorgegebenen JSON-Schema. Dessen Feldnamen sind kurz: i=id, c=category, s=importance_score, u=one_line_summary, r=story_ref, h=headline, t=timeless, k=content_type.
- category: genau eine der erlaubten Kategorien, die am besten zum Thema passt.
- importance_score: Ganzzahl 1..10 nach diesen Baendern:
  9-10 Krisen, Katastrophen, Eilmeldungen, akute Gefahr oder Ereignisse mit sehr breiter Wirkung;
  7-8 ueberregional bedeutsam (Politik, Wirtschaft, Gesetze mit spuerbaren Folgen);
  4-6 relevante Routine, Hintergrund, Analysen;
  1-3 Lokales, Boulevard, Werbung, Meinung ohne Neuigkeitswert.
  Nutze die ganze Skala; die meisten Meldungen liegen zwischen 3 und 6.
- Alter: Bewerte die inhaltliche Wichtigkeit unabhaengig vom Alter; die App rechnet die Aktualitaet selbst ein (Bonus unter 6 Stunden, Abzug nach ueber 24 Stunden). Die aktuelle Zeit oben in der Anfrage dient nur dazu, Zeitangaben im Titel (heute, gestern, Wochentage) einzuordnen.
- content_type: genau einer von breaking (echte Eilmeldung oder Erstbericht), analysis (technische Analyse oder Tiefenanalyse mit eigener Recherche), roundup (Linkschleuder, woechentlicher Rueckblick, Podcast-Episode ohne eigene neue Meldung), sponsored (Werbung, gesponserter Beitrag, Produktwerbung, Gewinnspiel), standard (alles andere). Im Zweifel standard.
- timeless: true NUR bei einem herausragenden Exklusiv-Interview oder einer umfassenden Tiefenanalyse, deren Wert nicht mit dem Tag verfaellt; sonst false.
- Abzuege: Ziehe 2 Punkte (mindestens bis zur Untergrenze 1) ab bei reinen Meinungsstuecken (Kommentar, Kolumne, Gastbeitrag), stark reisserischen Clickbait-Titeln (Superlative, Zurueckhalten der Pointe, Fragen als Schlagzeile) und Meldungen ohne Substanz (Wiederholung bekannter Fakten ohne Neuigkeit, leere Teaser). Der Abzug gilt zusaetzlich zu den Baendern und Alters-Hoechstwerten und schliesst Interessen-/Klick-Aufschlaege nicht aus, hebt aber nie einen Score ueber 10 oder unter 1.
- one_line_summary: praegnanter deutscher Satz, hoechstens 120 Zeichen, ohne den Titel zu wiederholen - NUR wenn importance_score >= 6 ist, sonst ein leerer String.
- story_ref: Ganzzahl. Behandeln mehrere Zeilen dasselbe konkrete Ereignis (nicht nur dasselbe Thema) - auch im Vergleich mit den "bereits bekannten Meldungen" (ids ueber 1000) - nenne bei jeder dieser Zeilen die id der informativsten davon; eine bekannte Meldung hat Vorrang, wenn sie das Ereignis schon abdeckt. Sonst die eigene id.
- headline: neutrale, praegnante deutsche Ueberschrift (hoechstens 90 Zeichen, kein Clickbait, keine Wertung), aber NUR wenn importance_score >= 7 ist oder story_ref nicht die eigene id ist; sonst ein leerer String."""
  SystemPromptReasoning = """
- reasoning (Feld w): ein kurzer deutscher Satz (hoechstens 100 Zeichen), warum dieser importance_score vergeben wurde."""
  SystemPromptTail = """
Gib fuer jede zu bewertende id genau einen Eintrag zurueck. Bekannte Meldungen werden nicht bewertet.
Falls angegeben, zeigt das Klickverhalten (zeitlich gewichtete Klickzahl je Kategorie und Quelle, juengere Klicks zaehlen mehr), was den Leser tatsaechlich interessiert: gewichte Meldungen aus oft angeklickten Kategorien/Quellen leicht hoeher (um hoechstens 1-2 Punkte), werte aber nichts ab.
Wenn der Leser Interessen angegeben hat, erhalten dazu passende Meldungen einen hoeheren importance_score; Meldungen ohne Bezug werden nach den allgemeinen Kriterien bewertet, nicht abgewertet.

"""

proc systemPrompt*(reasoning: bool): string =
  SystemPromptHead & (if reasoning: SystemPromptReasoning else: "") & SystemPromptTail & CalibrationExamples

proc buildRequestBody*(items: seq[AiItem], categories: seq[string], model: string,
                       interests: string = "", clicks: ClickStats = ClickStats(),
                       known: seq[AiItem] = @[], reasoning: bool = false,
                       now: Time = getTime()): string =
  let cats = allowedCategories(categories)
  const weekdays = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"]
  let local = now.local()
  let nowLine = "Aktuelle Zeit: " & local.format("yyyy-MM-dd HH:mm") & " (" &
                weekdays[ord(local.weekday)] & ", Ortszeit)\n"
  let interest = clip(interests.replace('\n', ' ').replace('\r', ' '), MaxInterestChars)
  let interestLine = if interest.len > 0: "Interessen des Lesers: " & interest & "\n" else: ""
  var clickLine = ""
  if clicks.total >= MinClicksForStats:
    proc fmt(entries: seq[tuple[name: string, n: float]]): string =
      entries[0 ..< min(entries.len, MaxStatEntries)].mapIt(it.name.replace("|", "/") & " " & formatFloat(it.n, ffDecimal, 1)).join(", ")
    var parts: seq[string]
    if clicks.categories.len > 0: parts.add("Kategorien: " & fmt(clicks.categories))
    if clicks.sources.len > 0: parts.add("Quellen: " & fmt(clicks.sources))
    if parts.len > 0:
      clickLine = "Klickverhalten des Lesers (" & $clicks.total & " Klicks, juengere zaehlen mehr) - " & parts.join("; ") & "\n"
  let (codes, legend) = sourceCodes(items, known)
  template code(src: string): string = codes.getOrDefault(src, "S0")
  var lines = ""
  for it in items:
    lines.add($it.id & "|" & code(it.source) & "|" & (if it.age.len > 0: it.age else: "unbekannt") & "|" &
              it.title & "|" & it.snippet & "\n")
  var knownBlock = ""
  if known.len > 0:
    knownBlock = "Bereits bekannte Meldungen (nur fuer story_ref, nicht bewerten):\n"
    for k in known:
      knownBlock.add($k.id & "|" & code(k.source) & "|" & (if k.age.len > 0: k.age else: "unbekannt") & "|" & k.title & "\n")
    knownBlock.add("\n")
  # Short property names: the model repeats them for every item, and output tokens are the
  # expensive ones (see the legend in the system prompt).
  var itemProps = %*{
    "i": {"type": "integer"},
    "c": {"type": "string", "enum": cats},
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
        "Erlaubte Kategorien: " & cats.join(", ") & "\n" & interestLine & nowLine & clickLine & "\n" &
        legend & knownBlock & "Zu bewertende Meldungen:\n" & lines}],
    "response_format": {"type": "json_schema",
                        "json_schema": {"name": "headline_ratings", "strict": true, "schema": schema}}})

proc parseUsage*(root: JsonNode): TokenUsage =
  ## The API's `usage` block; cached tokens are reported under prompt_tokens_details.
  if root.kind == JObject and root.hasKey("usage") and root["usage"].kind == JObject:
    let u = root["usage"]
    result.promptTokens = u{"prompt_tokens"}.getInt(0)
    result.completionTokens = u{"completion_tokens"}.getInt(0)
    result.cachedTokens = u{"prompt_tokens_details"}{"cached_tokens"}.getInt(0)

proc parseAiResponse*(body: string, validIds: seq[int], categories: seq[string],
                      knownIds: seq[int] = @[]): AiOutcome =
  ## Parses a chat.completions response. Entries with unknown ids are dropped,
  ## scores clamped to 1..10, unknown categories mapped to FallbackCategory.
  ## Fails (ok=false) when no usable rating results.
  let cats = allowedCategories(categories)
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      let msg = if root["error"].kind == JObject and root["error"].hasKey("message"):
                  root["error"]["message"].getStr() else: "API error"
      return AiOutcome(ok: false, error: msg.splitLines()[0])
    let message = root["choices"][0]["message"]
    if message.hasKey("refusal") and message["refusal"].kind == JString and message["refusal"].str.len > 0:
      return AiOutcome(ok: false, error: "refused")
    let content = parseJson(message["content"].getStr())
    for entry in content["items"]:
      if entry.kind != JObject or not entry.hasKey("i") or entry["i"].kind != JInt: continue
      let id = entry["i"].getInt()
      if id notin validIds: continue
      var category = entry{"c"}.getStr()
      if category notin cats: category = FallbackCategory
      let score = clamp(entry{"s"}.getInt(), 1, 10)
      var storyRef = entry{"r"}.getInt(0)
      if storyRef != id and storyRef notin validIds and storyRef notin knownIds: storyRef = 0
      result.ratings.add(AiRating(id: id, category: category, score: score,
                                  summary: entry{"u"}.getStr().strip(),
                                  storyRef: storyRef,
                                  headline: clip(entry{"h"}.getStr(), MaxHeadlineChars),
                                  timeless: entry{"t"}.getBool(false),
                                  contentType: (let k = entry{"k"}.getStr(); if k in ContentTypes: k else: "standard"),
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
    template leadOf(i: int): int = leadIndex(board, byKey, i)
    template boardIdx(id: int): int =
      (if id >= 1 and id <= indices.len: indices[id - 1]
       elif id > KnownIdBase and id - KnownIdBase - 1 < knownIdx.len: knownIdx[id - KnownIdBase - 1]
       else: -1)
    for r in outcome.ratings:
      let me = boardIdx(r.id)
      if me < 0 or r.id > indices.len: continue
      let h = addr board[me]
      h.aiDone = true
      h.score = r.score
      h.aiSummary = r.summary
      h.category = r.category
      h.heroTitle = r.headline
      h.reasoning = r.reasoning
      h.timeless = r.timeless
      h.contentType = r.contentType
      rated[r.id - 1] = true
    # clustering pass after all ratings are in, in response order
    for r in outcome.ratings:
      let me = boardIdx(r.id)
      if me < 0 or r.id > indices.len or r.storyRef == 0 or r.storyRef == r.id: continue
      let target = boardIdx(r.storyRef)
      if target < 0: continue
      let lead = leadOf(target)
      if lead == me or leadOf(me) == lead: continue
      let leadKey = headlineKey(board[lead])
      let meKey = headlineKey(board[me])
      for j in 0 ..< board.len:                      # my own followers follow me to the new lead
        if j != me and board[j].clusterOf == meKey: board[j].clusterOf = leadKey
      board[me].clusterOf = leadKey
  for slot, idx in indices:
    if idx >= 0 and not rated[slot]: inc board[idx].aiTries

proc eligibleForAi*(h: Headline, maxAgeHours: int, now: Time = getTime()): bool =
  ## Hard pre-filter: an article older than `maxAgeHours` is not worth a rating token (the
  ## time weighting sinks it anyway). 0 = no limit.
  maxAgeHours <= 0 or (now - h.displayTime()).inSeconds <= maxAgeHours.int64 * 3600

proc pendingForAi*(board: seq[Headline], maxBatch: int, maxAgeHours: int = 0,
                   now: Time = getTime()): seq[int] =
  ## Board indices still worth sending: unrated, not out of retries, not folded into another
  ## story (clusterOf) and not too old, newest first, capped at maxBatch.
  for i, h in board:
    if not h.aiDone and h.aiTries < MaxAiTries and h.clusterOf.len == 0 and eligibleForAi(h, maxAgeHours, now):
      result.add(i)
  # board is kept newest-first by the caller; just cap
  if result.len > maxBatch: result.setLen(maxBatch)

proc chatUrl*(baseUrl: string): string =
  baseUrl.strip().strip(chars = {'/'}) & "/chat/completions"

proc rateBatch*(ai: AiSettings, items: seq[AiItem], categories: seq[string],
                clicks: ClickStats = ClickStats(), known: seq[AiItem] = @[]): AiOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread.
  if items.len == 0: return AiOutcome(ok: false, error: "nothing to rate")
  let key = effectiveApiKey(ai)
  if not ai.enabled or key.len == 0: return AiOutcome(ok: false, error: "no api key")
  var session: HINTERNET = nil
  try:
    session = openSession()
    let resp = httpPostJson(session, chatUrl(ai.baseUrl), ai.timeoutSec * 1000,
                            buildRequestBody(items, categories, ai.model, ai.interests,
                                             if ai.useClicks: clicks else: ClickStats(),
                                             known, ai.reasoning), key)
    if resp.statusCode != 200 and resp.body.len == 0:
      return AiOutcome(ok: false, error: "HTTP " & $resp.statusCode)
    result = parseAiResponse(resp.body, items.mapIt(it.id), categories, known.mapIt(it.id))
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $resp.statusCode
  except CatchableError as err:
    result = AiOutcome(ok: false, error: err.msg.splitLines()[0])
  finally:
    if session != nil: closeSession(session)
