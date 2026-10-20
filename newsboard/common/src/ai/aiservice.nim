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

proc rateBatch*(ai: AiSettings, items: seq[AiItem], categories: seq[string], texts: PromptTexts,
                clicks: ClickStats = ClickStats(), known: seq[AiItem] = @[],
                topics: TopicHints = TopicHints()): AiOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread (the texts come in as a value).
  if items.len == 0: return AiOutcome(ok: false, error: "nothing to rate")
  let apiKey = effectiveApiKey(ai)
  if not ai.enabled or apiKey.len == 0: return AiOutcome(ok: false, error: "no api key")
  var session: HttpSession = nil
  try:
    session = openSession("Newsboard/1.0")
    let response = httpPostJson(session, chatUrl(ai.baseUrl), ai.timeoutSec * 1000,
                            buildRequestBody(items, categories, ai.model, ai.interests,
                                             if ai.useClicks: clicks else: ClickStats(),
                                             known, ai.reasoning, topics = (if ai.useClicks: topics else: TopicHints()),
                                             preferred = ai.preferredCategories, avoided = ai.avoidedCategories,
                                             texts = texts), apiKey)
    if response.statusCode != 200 and response.body.len == 0:
      return AiOutcome(ok: false, error: "HTTP " & $response.statusCode)
    result = parseAiResponse(response.body, items.mapIt(it.id), categories, known.mapIt(it.id))
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $response.statusCode
  except CatchableError as err:
    result = AiOutcome(ok: false, error: err.msg.splitLines()[0])
  finally:
    if session != nil: closeSession(session)
