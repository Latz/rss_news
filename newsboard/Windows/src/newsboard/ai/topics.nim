## Distils the reader's feedback into two short topic lists (boost / suppress) with one small AI
## request: titles of articles the reader saved or opened (positive) and dismissed (negative),
## plus the previous lists, go in; `{"boost_topics": [...], "suppress_topics": [...]}` comes out.
## The lists are fed back into the rating prompt (aiservice.buildRequestBody). Prompt building and
## parsing are pure and unit-tested; only `distillTopics` touches the network.

import std/[json, strutils, sequtils, times]
import ../model, ../config
import winhttp_backend
import ./aiservice

const
  MaxTopics* = 8
  MaxTopicChars* = 40
  MinPendingSignals* = 6                 # new signals before another distillation
  MinDistillGapSeconds* = 6 * 3600
  MaxTitlesPerGroup* = 25

type
  TopicsOutcome* = object
    ok*: bool
    error*: string
    hints*: TopicHints                   # boost/suppress only; the caller stamps updatedAt/pending
    usage*: TokenUsage

proc topicsDue*(hints: TopicHints, now: Time = getTime()): bool =
  ## Enough new signals, and not distilled within the last MinDistillGapSeconds.
  hints.pending >= MinPendingSignals and now.toUnix() - hints.updatedAt >= MinDistillGapSeconds

proc cleanTopics*(raw: seq[string], exclude: seq[string] = @[]): seq[string] =
  ## Single-line, trimmed, at most MaxTopicChars, unique (case-insensitive), at most MaxTopics, and
  ## none of `exclude` -- so a topic never sits in both lists and the prompt cannot be smuggled
  ## extra lines through a topic.
  var seen: seq[string]
  for topic in raw:
    let single = topic.splitWhitespace().join(" ")
    let clipped = if single.len > MaxTopicChars: clip(single, MaxTopicChars).strip(chars = {'.'}) else: single
    let lowered = clipped.toLowerAscii()
    if clipped.len == 0 or lowered in seen or exclude.anyIt(it.toLowerAscii() == lowered): continue
    seen.add(lowered)
    result.add(clipped)
    if result.len >= MaxTopics: break

const TopicsSystemPrompt = """Verdichtet Leseverhalten zu Themenlisten. Eingabe: bisherige Listen, Titel gemerkter/geoeffneter Artikel (positiv), Titel ausgeblendeter Artikel (negativ). Ausgabe NUR JSON:
{"boost_topics":["Thema"],"suppress_topics":["Thema"]}

| Feld | Regel |
|---|---|
| boost_topics | max. 8 kurze deutsche Themen (1-3 Woerter), die der Leser haeufiger sehen will |
| suppress_topics | max. 8 kurze deutsche Themen, die er seltener sehen will |
| alle | Thema stuetzt sich auf mehrere Titel oder folgt eindeutig aus einem; bisherige Eintraege behalten, solange nicht widerlegt; nie in beiden Listen; keine Namen von Privatpersonen |"""

proc buildTopicsRequest*(positive, negative: seq[string], current: TopicHints, model: string): string =
  proc bullets(titles: seq[string]): string =
    titles.mapIt("- " & it.replace('\n', ' ')).join("\n")
  let schema = %*{
    "type": "object",
    "properties": {"boost_topics": {"type": "array", "items": {"type": "string"}},
                   "suppress_topics": {"type": "array", "items": {"type": "string"}}},
    "required": ["boost_topics", "suppress_topics"],
    "additionalProperties": false}
  let userText = "Bisher: Boost: [" & current.boost.join(", ") & "] Suppress: [" & current.suppress.join(", ") & "]\n" &
                 "Positiv:\n" & bullets(positive) & "\nNegativ:\n" & bullets(negative) & "\n"
  $(%*{
    "model": model,
    "temperature": 0,
    "messages": [{"role": "system", "content": TopicsSystemPrompt}, {"role": "user", "content": userText}],
    "response_format": {"type": "json_schema",
                        "json_schema": {"name": "user_interests", "strict": true, "schema": schema}}})

proc parseTopicsResponse*(body: string): TopicsOutcome =
  ## Reads a chat.completions answer; tolerates a ```json fence. Fails when the lists are missing
  ## or both come out empty.
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      let errorMessage = if root["error"].kind == JObject and root["error"].hasKey("message"):
                           root["error"]["message"].getStr() else: "API error"
      return TopicsOutcome(ok: false, error: errorMessage.splitLines()[0])
    let message = root["choices"][0]["message"]
    if message.hasKey("refusal") and message["refusal"].kind == JString and message["refusal"].str.len > 0:
      return TopicsOutcome(ok: false, error: "refused")
    let content = parseJson(unwrapJson(message["content"].getStr()))
    proc strings(key: string): seq[string] =
      if content.hasKey(key) and content[key].kind == JArray:
        for item in content[key]:
          if item.kind == JString: result.add(item.str)
    let boost = cleanTopics(strings("boost_topics"))
    let suppress = cleanTopics(strings("suppress_topics"), exclude = boost)
    if boost.len == 0 and suppress.len == 0: return TopicsOutcome(ok: false, error: "no topics")
    TopicsOutcome(ok: true, hints: TopicHints(boost: boost, suppress: suppress), usage: parseUsage(root))
  except CatchableError as err:
    TopicsOutcome(ok: false, error: "bad response: " & err.msg.splitLines()[0])

proc distillTopics*(ai: AiSettings, positive, negative: seq[string], current: TopicHints): TopicsOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread.
  if positive.len == 0 and negative.len == 0: return TopicsOutcome(ok: false, error: "no signals")
  let apiKey = effectiveApiKey(ai)
  if not ai.enabled or apiKey.len == 0: return TopicsOutcome(ok: false, error: "no api key")
  var session: HINTERNET = nil
  try:
    session = openSession("Newsboard/1.0")
    let response = httpPostJson(session, chatUrl(ai.baseUrl), ai.timeoutSec * 1000,
                                buildTopicsRequest(positive, negative, current, ai.model), apiKey)
    if response.statusCode != 200 and response.body.len == 0:
      return TopicsOutcome(ok: false, error: "HTTP " & $response.statusCode)
    result = parseTopicsResponse(response.body)
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $response.statusCode
  except CatchableError as err:
    result = TopicsOutcome(ok: false, error: err.msg.splitLines()[0])
  finally:
    if session != nil: closeSession(session)
