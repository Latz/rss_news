## For tools/rankbench.nim, not part of the tests: rate a frozen copy of articles.json with the user's AI settings and write gold.json
## (headlineKey -> score, category, contentType). Usage: rankgold <articles.json> <gold.json> [batch]
## Uses settings.json (API key, model) and costs API tokens (3,100 titles with gpt-4.1-mini: about 0.36 $).
import std/[os, json, times, strutils]
import config, model, store, dedup
import ai/[aiservice, aiprompt, aitypes]

var gold = if fileExists(paramStr(2)): parseFile(paramStr(2)) else: newJObject()   # a rerun rates only what is missing
var articles: seq[Headline]
for article in loadArticles(paramStr(1)):
  # like the app: folded copies and locally judged junk never go to the AI
  if not gold.hasKey(headlineKey(article)) and article.clusterOf.len == 0 and not article.aiDone: articles.add article
var settings = loadSettings()
settings.ai.enabled = true
doAssert effectiveApiKey(settings.ai).len > 0, "no API key"
let texts = promptTexts()
var usageIn, usageOut = 0
var start = 0
let batch = if paramCount() >= 3: parseInt(paramStr(3)) else: max(10, settings.ai.maxBatch)
while start < articles.len:
  let part = articles[start ..< min(start + batch, articles.len)]
  var outcome: AiOutcome
  for attempt in 1 .. 3:
    outcome = rateBatch(settings.ai, toAiItems(part, getTime(), settings.ai.snippetChars, texts), @[], texts)
    if outcome.ok: break
    echo "batch ", start, " attempt ", attempt, ": ", outcome.error
  for rating in outcome.ratings:
    let article = part[rating.id - 1]
    gold[headlineKey(article)] = %*{"score": rating.score, "category": rating.category, "type": rating.contentType}
  usageIn += outcome.usage.promptTokens
  usageOut += outcome.usage.completionTokens
  echo "batch ", start, ": ", outcome.ratings.len, "/", part.len, " rated"
  start += batch
writeFile(paramStr(2), gold.pretty)
echo "rated ", gold.len, " of ", articles.len, "; tokens in ", usageIn, " out ", usageOut
