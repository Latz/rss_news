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

import std/[strutils, sequtils]
import ../model, ../config
import feedcore/http
import ./[aitypes, aiprompt, airesponse]

export aitypes, aiprompt, airesponse

proc chatUrl*(baseUrl: string): string =
  baseUrl.strip().strip(chars = {'/'}) & "/chat/completions"

proc groupBatch*(aiSettings: AiSettings, titles: seq[string]): AiOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread.
  let apiKey = effectiveApiKey(aiSettings)
  if not aiSettings.enabled or apiKey.len == 0: return AiOutcome(grouping: true, error: "no api key")
  var session: HttpSession = nil
  try:
    session = openSession("Newsboard/1.0")
    let response = httpPostJson(session, chatUrl(aiSettings.baseUrl), aiSettings.timeoutSec * 1000,
                                buildGroupRequest(titles, aiSettings.model), apiKey)
    if response.statusCode != 200 and response.body.len == 0:
      return AiOutcome(grouping: true, error: "HTTP " & $response.statusCode)
    result = parseGroupResponse(response.body)
  except CatchableError as err:
    result = AiOutcome(grouping: true, error: err.msg.splitLines()[0])
  finally:
    if session != nil: closeSession(session)

proc rateBatch*(aiSettings: AiSettings, items: seq[AiItem], categories: seq[string], texts: PromptTexts,
                clicks: ClickStats = ClickStats(), known: seq[AiItem] = @[],
                topics: TopicHints = TopicHints()): AiOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread (the texts come in as a value).
  if items.len == 0: return AiOutcome(ok: false, error: "nothing to rate")
  let apiKey = effectiveApiKey(aiSettings)
  if not aiSettings.enabled or apiKey.len == 0: return AiOutcome(ok: false, error: "no api key")
  var session: HttpSession = nil
  try:
    session = openSession("Newsboard/1.0")
    let response = httpPostJson(session, chatUrl(aiSettings.baseUrl), aiSettings.timeoutSec * 1000,
                            buildRequestBody(items, categories, aiSettings.model, aiSettings.interests,
                                             if aiSettings.useClicks: clicks else: ClickStats(),
                                             known, aiSettings.reasoning, topics = (if aiSettings.useClicks: topics else: TopicHints()),
                                             preferred = aiSettings.preferredCategories, avoided = aiSettings.avoidedCategories,
                                             texts = texts), apiKey)
    if response.statusCode != 200 and response.body.len == 0:
      return AiOutcome(ok: false, error: "HTTP " & $response.statusCode)
    result = parseAiResponse(response.body, items.mapIt(it.id), categories, known.mapIt(it.id))
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $response.statusCode
  except CatchableError as err:
    result = AiOutcome(ok: false, error: err.msg.splitLines()[0])
  finally:
    if session != nil: closeSession(session)
