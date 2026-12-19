## The AI request: prompt texts, article reduction to `id|source|age|title|snippet` lines, clustering context and the JSON
## request body. Pure, no network (see aiservice.nim for the call).

import std/[json, strutils, sequtils, times, tables, sets]
import ../model, ../dedup, ../i18n
import ./aitypes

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

type
  PromptTexts* = object
    ## Every piece of the AI requests as plain strings. The worker thread gets this object by value (it must not
    ## read the translation catalogue itself); `promptTexts()` builds it on the main thread.
    systemHead*, systemReasoning*, systemTail*, calibration*: string
    categories*, preferred*, avoid*, interests*, timeLabel*, clicks*, sources*, known*, newStories*: string
    ageJustNow*, ageUnknown*, ageMinutes*, ageHours*, ageDay*, ageDays*: string   # the age patterns hold {0}
    weekdays*: array[7, string]
    topicsSystem*, topicsSoFar*, topicsPositive*, topicsNegative*: string

proc promptTexts*(): PromptTexts =
  ## The prompts and labels of the AI requests. They are always English (the models follow English instructions best,
  ## and one text serves every interface language); only the language the model WRITES in follows the interface
  ## language: `{lang}` below is the language's own name ("English", "Deutsch", "Francais" ...).
  let language = languageName()
  proc forLanguage(text: string): string = text.replace("{lang}", language)
  PromptTexts(
    systemHead: forLanguage("""Editor: prioritises headlines. Input per line: id|source code|age|title|teaser (codes: "Sources:"). Output ONLY JSON, one entry per id to rate, do not rate known stories (ids > 1000). Write category, summary and headline in {lang}:
{"items":[{"i":1,"c":"Category","s":7,"u":"","r":0,"h":"","t":false,"k":"standard"}]}
{"i":"id",
"c":"category: 1-2 words in {lang}, the topic of the story; use a Preferred or existing category (exact name) ONLY if the story clearly belongs there by content - a country or region counts only if the story is about it, never because of the source's origin or language (Avoid: if a story fits there, use exactly that name); otherwise, if fewer than 8 categories exist, create a new one, else the literal word Sonstiges",
"s":"importance_score 1-10: 9-10 crisis, disaster, breaking news, very broad impact; 7-8 nationally significant; 4-6 routine, background, analysis; 1-3 local, tabloid, advertising. Use the whole scale, mostly 3-6",
"u":"one_line_summary: one sentence in {lang}, max. 120 characters, without repeating the title; ONLY if s >= 6, otherwise empty",
"r":"story_ref: the same concrete event in several lines (known ones too): give all of them the id of the most informative one (prefer known ones), otherwise their own id",
"h":"headline: neutral headline in {lang}, max. 90 characters; ONLY if s >= 7 or r != i, otherwise empty",
"t":"timeless: true ONLY for an exclusive interview or in-depth analysis whose value does not decay with the day",
"k":"content_type: breaking (breaking news, first report) / analysis (in-depth analysis with own research) / roundup (link dump, review, podcast) / sponsored (advertising, giveaway) / standard (the rest, when in doubt)""""),
    systemReasoning: forLanguage(""",
"w":"reasoning: one sentence in {lang}, max. 100 characters""""),
    systemTail: """}
Rules:
{"Age":"s rates independently of age (the app factors in freshness itself: bonus < 6 h, penalty > 24 h); use the time only for dates in the title",
"Penalty":"s -2 (min. 1) for opinion pieces (comment, column), clickbait (superlatives, question as headline), stories without substance (nothing new, empty teaser); in addition to the bands",
"Clicks":"much-clicked categories/sources: s at most +1-2, never downgrade",
"Interests":"matching stories higher, do not downgrade the others",
"Boost/Suppress":"learned topics: matching s +1-2 resp. -1-2, otherwise unchanged; s stays in 1..10"}""",
    calibration: """Calibration examples [title,age,s]:
[["Severe earthquake shakes major city, hundreds feared dead","1 h",10],
["Parliament passes law with noticeable consequences for millions of households","3 h",7],
["Study: industry expects slightly rising sales","5 h",5],
["Manufacturer releases software update","2 h",3],
["Local club celebrates 50th anniversary","4 h",1]]""",
    categories: "Categories", preferred: "Preferred", avoid: "Avoid",
    interests: "Interests", timeLabel: "Time", clicks: "Clicks",
    sources: "Sources", known: "Known (story_ref only)", newStories: "New",
    ageJustNow: "just now", ageUnknown: "unknown", ageMinutes: "{0} min ago",
    ageHours: "{0} h ago", ageDay: "{0} day ago", ageDays: "{0} days ago",
    weekdays: ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"],
    topicsSystem: forLanguage("""Condenses reading behaviour into topic lists. Input: previous lists, titles of saved/opened articles (positive), titles of hidden articles (negative). Output ONLY JSON:
{"boost_topics":["Topic"],"suppress_topics":["Topic"]}

| Field | Rule |
|---|---|
| boost_topics | max. 8 short topics in {lang} (1-3 words) the reader wants to see more often |
| suppress_topics | max. 8 short topics in {lang} he wants to see less often |
| all | topic rests on several titles or follows clearly from one; keep previous entries unless contradicted; never in both lists; no names of private persons |"""),
    topicsSoFar: "So far", topicsPositive: "Positive", topicsNegative: "Negative")

proc fillIn*(pattern: string, args: varargs[string, `$`]): string =
  ## {0}, {1} ... replaced by the arguments.
  result = pattern
  for index, value in args: result = result.replace("{" & $index & "}", value)

proc ageLabel*(articleTime, now: Time, texts: PromptTexts = promptTexts()): string =
  ## Age of an article for the prompt: "20 min ago", "3 h ago", "2 days ago", else "unknown" (in `texts`).
  if articleTime.toUnix() <= 0: return texts.ageUnknown
  let ageSeconds = (now - articleTime).inSeconds
  if ageSeconds < 0: texts.ageJustNow
  elif ageSeconds < 3600: fillIn(texts.ageMinutes, max(ageSeconds div 60, 1))
  elif ageSeconds < 86400: fillIn(texts.ageHours, ageSeconds div 3600)
  else:
    let days = ageSeconds div 86400
    fillIn(if days == 1: texts.ageDay else: texts.ageDays, days)

proc toAiItems*(articles: seq[Headline], now: Time = getTime(),
                snippetChars: int = MaxSnippetChars, texts: PromptTexts = promptTexts()): seq[AiItem] =
  for position, article in articles:
    result.add(AiItem(id: position + 1, source: article.feedTitle.replace("|", "/"),
                      age: ageLabel(article.displayTime(), now, texts),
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
                   now: Time = getTime(), texts: PromptTexts = promptTexts()): tuple[items: seq[AiItem], indices: seq[int]] =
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
                            age: ageLabel(candidate.displayTime(), now, texts),
                            title: clip(candidate.title, MaxKnownTitleChars).replace("|", "/")))
    result.indices.add(boardIndex)

proc sourceCodes*(items, known: seq[AiItem], sourcesLabel: string = "Sources"): tuple[codes: Table[string, string], legend: string] =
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
  result.legend = if parts.len > 0: sourcesLabel & ": " & parts.join(", ") & "\n" else: ""

proc cleanCategory*(raw: string, known: seq[string] = @[]): string =
  ## A category name from the model: single line, at most MaxCategoryChars, empty -> FallbackCategory;
  ## a name that matches a known one (case-insensitive) takes the known spelling.
  let single = raw.splitWhitespace().join(" ")
  let clipped = clipCategory(single).strip(chars = {'.', ' '})
  if clipped.len == 0: return FallbackCategory
  # an English answer for "nothing fits" is still the (stored) fallback, never a tab of its own
  for synonym in ["other", "misc", "miscellaneous", "others", "sonstige", "sonstiges"]:
    if clipped.toLowerAscii() == synonym: return FallbackCategory
  for name in known:
    if sameCategory(name, clipped): return name
  clipped

const
  MaxInterestChars* = 600
  MinClicksForStats* = 5     # fewer clicks than this are noise, not sent
  MaxStatEntries*   = 6      # top categories / sources listed in the prompt

proc systemPrompt*(reasoning: bool, texts: PromptTexts = promptTexts()): string =
  ## Intro + one-line example, field rules as a JSON object (the reasoning field is spliced in as its last
  ## key), rule object, calibration examples. Every part is a plain text, so the longest possible prefix stays
  ## identical between requests of one language (only the name of the answer language varies).
  texts.systemHead & (if reasoning: texts.systemReasoning else: "") & "\n" &
    texts.systemTail & "\n\n" & texts.calibration

const GroupPrompt = """Input per line: id|headline. Find the headlines that report the same concrete event or news item, also when worded completely differently. The same topic, person, place or series of events is NOT enough. Output ONLY JSON {"groups":[[id,id]]}: one list per event with two or more headlines, no id twice, [] if there is none."""

proc buildGroupRequest*(titles: seq[string], model: string): string =
  ## Ids are 1-based positions in `titles`. Only titles go out, so hundreds fit into one cheap request.
  var lines = ""
  for position, title in titles:
    lines.add($(position + 1) & "|" & clip(title.replace('\n', ' ').replace('\r', ' '), MaxTitleChars) & "\n")
  let schema = %*{
    "type": "object",
    "properties": {"groups": {"type": "array", "items": {"type": "array", "items": {"type": "integer"}}}},
    "required": ["groups"],
    "additionalProperties": false}
  $(%*{
    "model": model,
    "temperature": 0,
    "messages": [{"role": "system", "content": GroupPrompt}, {"role": "user", "content": lines}],
    "response_format": {"type": "json_schema",
                        "json_schema": {"name": "story_groups", "strict": true, "schema": schema}}})

proc buildRequestBody*(items: seq[AiItem], categories: seq[string], model: string,
                       interests: string = "", clicks: ClickStats = ClickStats(),
                       known: seq[AiItem] = @[], reasoning: bool = false,
                       now: Time = getTime(), topics: TopicHints = TopicHints(),
                       preferred: seq[string] = @[], avoided: seq[string] = @[],
                       texts: PromptTexts = promptTexts()): string =
  let cats = categories.filterIt(it.len > 0)
  let local = now.local()
  let nowLine = texts.timeLabel & ": " & local.format("yyyy-MM-dd HH:mm") & " " & texts.weekdays[ord(local.weekday)] & "\n"
  let interest = clip(interests.replace('\n', ' ').replace('\r', ' '), MaxInterestChars)
  let interestLine = if interest.len > 0: texts.interests & ": " & interest & "\n" else: ""
  let topicLines = if topics.boost.len + topics.suppress.len == 0: "" else:
                     "Boost: [" & topics.boost.join(", ") & "] Suppress: [" & topics.suppress.join(", ") & "]\n"
  var clickLine = ""
  if clicks.total >= MinClicksForStats:
    proc formatStats(entries: seq[tuple[name: string, n: float]]): string =
      entries[0 ..< min(entries.len, MaxStatEntries)].mapIt(it.name.replace("|", "/") & " " & formatFloat(it.n, ffDecimal, 1)).join(", ")
    var parts: seq[string]
    if clicks.categories.len > 0: parts.add(texts.categories & "[" & formatStats(clicks.categories) & "]")
    if clicks.sources.len > 0: parts.add(texts.sources & "[" & formatStats(clicks.sources) & "]")
    if parts.len > 0:
      clickLine = texts.clicks & ": " & $clicks.total & " " & parts.join(" ") & "\n"
  let (codes, legend) = sourceCodes(items, known, texts.sources)
  template code(source: string): string = codes.getOrDefault(source, "S0")
  var lines = ""
  for item in items:
    lines.add($item.id & "|" & code(item.source) & "|" & (if item.age.len > 0: item.age else: texts.ageUnknown) & "|" &
              item.title & "|" & item.snippet & "\n")
  var knownBlock = ""
  if known.len > 0:
    knownBlock = texts.known & ":\n"
    for knownItem in known:
      knownBlock.add($knownItem.id & "|" & code(knownItem.source) & "|" &
                     (if knownItem.age.len > 0: knownItem.age else: texts.ageUnknown) & "|" & knownItem.title & "\n")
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
      {"role": "system", "content": systemPrompt(reasoning, texts)},
      {"role": "user", "content":
        # static lines first, then the ones that change per request: together with the system
        # prompt and the schema this keeps the longest possible prefix identical between
        # requests, which the API caches at a discount (from 1024 tokens on)
        texts.categories & ": [" & cats.join(", ") & "]\n" &
        (if preferred.len > 0: texts.preferred & ": [" & preferred.join(", ") & "]\n" else: "") &
        (if avoided.len > 0: texts.avoid & ": [" & avoided.join(", ") & "]\n" else: "") &
        interestLine & topicLines & nowLine & clickLine &
        legend & knownBlock & texts.newStories & ":\n" & lines}],
    "response_format": {"type": "json_schema",
                        "json_schema": {"name": "headline_ratings", "strict": true, "schema": schema}}})
