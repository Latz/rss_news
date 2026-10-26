## Optional local clustering of new articles by embedding similarity, BEFORE the
## ranking LLM sees them (settings: ai.embeddings, off by default).
##
## One cheap request (OpenAI-style /embeddings, text-embedding-3-small at 256
## dimensions) vectorises title + start of the teaser of the articles that have no
## vector yet. Cosine similarity >= ai.clusterThreshold (default 0.82) folds an
## article into the story of its most similar neighbour on the board; articles folded
## in this way (`clusterOf` set) are never sent to the ranking LLM (see
## aiservice.pendingForAi). Vectors are stored quantised (x10000 as int16) in
## articles.json so each article is embedded once.
##
## Everything except `embedBatch` is pure and unit-tested. Any failure leaves the
## board untouched; the AI's own story_ref clustering still works afterwards.

import std/[json, strutils, sequtils, math]
import ../model, ../config, ../dedup
import feedcore/http
import ./aiservice

const
  EmbeddingDims*   = 256     # `dimensions` for text-embedding-3-* (smaller = cheaper to store/compare)
  EmbedTeaserChars = 300
  MaxEmbedBatch*   = 200     # articles embedded per request
  Quant            = 10000.0 # int16 quantisation of a unit vector's components

type
  EmbedOutcome* = object
    ok*: bool
    error*: string
    vectors*: seq[seq[int16]]   # one quantised vector per requested text, in order
    tokens*: int                # tokens billed for the request (usage.total_tokens)

proc embeddingsEnabled*(aiSettings: AiSettings): bool = aiAvailable(aiSettings) and aiSettings.embeddings

proc embeddingText*(headline: Headline): string =
  let teaser = clip(headline.summary, EmbedTeaserChars)
  if teaser.len > 0: headline.title & ". " & teaser else: headline.title

proc embeddingsUrl*(baseUrl: string): string =
  baseUrl.strip().strip(chars = {'/'}) & "/embeddings"

proc buildEmbeddingBody*(texts: seq[string], model: string): string =
  var body = %*{"model": model, "input": texts, "encoding_format": "float"}
  if model.startsWith("text-embedding-3"): body["dimensions"] = %EmbeddingDims   # not supported by older models
  $body

proc quantize*(vector: seq[float]): seq[int16] =
  ## L2-normalises and scales to int16; an all-zero vector gives @[] (= "no vector").
  var norm = 0.0
  for component in vector: norm += component * component
  norm = sqrt(norm)
  if norm == 0.0: return @[]
  for component in vector: result.add(int16(round(component / norm * Quant)))

proc cosine*(first, second: seq[int16]): float =
  ## 0.0 for missing vectors or vectors of different length (e.g. after a model change).
  if first.len == 0 or first.len != second.len: return 0.0
  var dot, firstNormSquared, secondNormSquared = 0.0
  for dim in 0 ..< first.len:
    let x = first[dim].float
    let y = second[dim].float
    dot += x * y; firstNormSquared += x * x; secondNormSquared += y * y
  if firstNormSquared == 0.0 or secondNormSquared == 0.0: 0.0 else: dot / sqrt(firstNormSquared * secondNormSquared)

proc parseEmbeddingResponse*(body: string, count: int): EmbedOutcome =
  ## Reads {"data": [{"index": i, "embedding": [...]}, ...]} into `count` vectors ordered by
  ## index; fails if any is missing, so a short answer can never shift vectors onto the wrong article.
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      let errorMessage = if root["error"].kind == JObject and root["error"].hasKey("message"):
                  root["error"]["message"].getStr() else: "API error"
      return EmbedOutcome(ok: false, error: errorMessage.splitLines()[0])
    var vectors = newSeq[seq[int16]](count)
    var receivedCount = 0
    for entry in root["data"]:
      let textIndex = entry["index"].getInt(-1)
      if textIndex < 0 or textIndex >= count: continue
      let vector = quantize(entry["embedding"].getElems().mapIt(it.getFloat()))
      if vector.len == 0: continue
      if vectors[textIndex].len == 0: inc receivedCount
      vectors[textIndex] = vector
    if receivedCount < count: return EmbedOutcome(ok: false, error: "incomplete embeddings (" & $receivedCount & "/" & $count & ")")
    EmbedOutcome(ok: true, vectors: vectors, tokens: root{"usage"}{"total_tokens"}.getInt(0))
  except CatchableError as err:
    EmbedOutcome(ok: false, error: "bad response: " & err.msg.splitLines()[0])

proc embedBatch*(aiSettings: AiSettings, texts: seq[string]): EmbedOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread.
  if texts.len == 0: return EmbedOutcome(ok: true)
  let apiKey = effectiveApiKey(aiSettings)
  if not embeddingsEnabled(aiSettings): return EmbedOutcome(ok: false, error: "embeddings off")
  var session: HttpSession = nil
  try:
    session = openSession("Newsboard/1.0")
    let response = httpPostJson(session, embeddingsUrl(aiSettings.baseUrl), aiSettings.timeoutSec * 1000,
                                buildEmbeddingBody(texts, aiSettings.embeddingModel), apiKey)
    if response.statusCode != 200 and response.body.len == 0:
      return EmbedOutcome(ok: false, error: "HTTP " & $response.statusCode)
    result = parseEmbeddingResponse(response.body, texts.len)
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $response.statusCode
  except CatchableError as err:
    result = EmbedOutcome(ok: false, error: err.msg.splitLines()[0])
  finally:
    if session != nil: closeSession(session)

proc clusterByEmbedding*(board: var seq[Headline], candidates: seq[int], threshold: float): int =
  ## Folds each candidate (a freshly embedded article) into the story of its most similar
  ## neighbour when cosine >= threshold. Of the two stories the lead is the one the AI has
  ## already rated, else the one with the longer description (the more informative teaser),
  ## else the existing one. Followers of the losing lead move to the winner. Returns the
  ## number of merges.
  let byKey = keyIndex(board)
  template leadOf(boardIndex: int): int = leadIndex(board, byKey, boardIndex)
  for candidate in candidates:
    if candidate < 0 or candidate >= board.len or board[candidate].emb.len == 0: continue
    var bestNeighbour = -1
    var bestSimilarity = threshold
    for other in 0 ..< board.len:
      if other == candidate or board[other].emb.len == 0 or leadOf(other) == leadOf(candidate): continue
      let similarity = cosine(board[candidate].emb, board[other].emb)
      if similarity >= bestSimilarity:
        bestSimilarity = similarity; bestNeighbour = other
    if bestNeighbour < 0: continue
    let candidateLead = leadOf(candidate)
    let neighbourLead = leadOf(bestNeighbour)
    let candidateLeadWins = if board[candidateLead].aiDone != board[neighbourLead].aiDone: board[candidateLead].aiDone
                            else: board[candidateLead].summary.len > board[neighbourLead].summary.len
    let (winner, loser) = if candidateLeadWins: (candidateLead, neighbourLead) else: (neighbourLead, candidateLead)
    let winnerKey = headlineKey(board[winner])
    let loserKey = headlineKey(board[loser])
    for member in 0 ..< board.len:
      if member != winner and (member == loser or board[member].clusterOf == loserKey): board[member].clusterOf = winnerKey
    board[winner].clusterOf = ""
    inc result
