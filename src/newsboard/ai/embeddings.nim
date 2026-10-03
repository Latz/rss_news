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
import ../fetcher/winhttp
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

proc embeddingsEnabled*(ai: AiSettings): bool = aiAvailable(ai) and ai.embeddings

proc embeddingText*(h: Headline): string =
  let teaser = clip(h.summary, EmbedTeaserChars)
  if teaser.len > 0: h.title & ". " & teaser else: h.title

proc embeddingsUrl*(baseUrl: string): string =
  baseUrl.strip().strip(chars = {'/'}) & "/embeddings"

proc buildEmbeddingBody*(texts: seq[string], model: string): string =
  var body = %*{"model": model, "input": texts, "encoding_format": "float"}
  if model.startsWith("text-embedding-3"): body["dimensions"] = %EmbeddingDims   # not supported by older models
  $body

proc quantize*(v: seq[float]): seq[int16] =
  ## L2-normalises and scales to int16; an all-zero vector gives @[] (= "no vector").
  var norm = 0.0
  for x in v: norm += x * x
  norm = sqrt(norm)
  if norm == 0.0: return @[]
  for x in v: result.add(int16(round(x / norm * Quant)))

proc cosine*(a, b: seq[int16]): float =
  ## 0.0 for missing vectors or vectors of different length (e.g. after a model change).
  if a.len == 0 or a.len != b.len: return 0.0
  var dot, na, nb = 0.0
  for i in 0 ..< a.len:
    let x = a[i].float
    let y = b[i].float
    dot += x * y; na += x * x; nb += y * y
  if na == 0.0 or nb == 0.0: 0.0 else: dot / sqrt(na * nb)

proc parseEmbeddingResponse*(body: string, count: int): EmbedOutcome =
  ## Reads {"data": [{"index": i, "embedding": [...]}, ...]} into `count` vectors ordered by
  ## index; fails if any is missing, so a short answer can never shift vectors onto the wrong article.
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      let msg = if root["error"].kind == JObject and root["error"].hasKey("message"):
                  root["error"]["message"].getStr() else: "API error"
      return EmbedOutcome(ok: false, error: msg.splitLines()[0])
    var vectors = newSeq[seq[int16]](count)
    var got = 0
    for entry in root["data"]:
      let idx = entry["index"].getInt(-1)
      if idx < 0 or idx >= count: continue
      let v = quantize(entry["embedding"].getElems().mapIt(it.getFloat()))
      if v.len == 0: continue
      if vectors[idx].len == 0: inc got
      vectors[idx] = v
    if got < count: return EmbedOutcome(ok: false, error: "incomplete embeddings (" & $got & "/" & $count & ")")
    EmbedOutcome(ok: true, vectors: vectors, tokens: root{"usage"}{"total_tokens"}.getInt(0))
  except CatchableError as err:
    EmbedOutcome(ok: false, error: "bad response: " & err.msg.splitLines()[0])

proc embedBatch*(ai: AiSettings, texts: seq[string]): EmbedOutcome =
  ## One HTTPS request. Never raises. Safe to call from a worker thread.
  if texts.len == 0: return EmbedOutcome(ok: true)
  let key = effectiveApiKey(ai)
  if not embeddingsEnabled(ai): return EmbedOutcome(ok: false, error: "embeddings off")
  var session: HINTERNET = nil
  try:
    session = openSession()
    let resp = httpPostJson(session, embeddingsUrl(ai.baseUrl), ai.timeoutSec * 1000,
                            buildEmbeddingBody(texts, ai.embeddingModel), key)
    if resp.statusCode != 200 and resp.body.len == 0:
      return EmbedOutcome(ok: false, error: "HTTP " & $resp.statusCode)
    result = parseEmbeddingResponse(resp.body, texts.len)
    if not result.ok and result.error.len == 0: result.error = "HTTP " & $resp.statusCode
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
  template leadOf(i: int): int = leadIndex(board, byKey, i)
  for i in candidates:
    if i < 0 or i >= board.len or board[i].emb.len == 0: continue
    var best = -1
    var bestSim = threshold
    for j in 0 ..< board.len:
      if j == i or board[j].emb.len == 0 or leadOf(j) == leadOf(i): continue
      let sim = cosine(board[i].emb, board[j].emb)
      if sim >= bestSim:
        bestSim = sim; best = j
    if best < 0: continue
    let a = leadOf(i)
    let b = leadOf(best)
    let aWins = if board[a].aiDone != board[b].aiDone: board[a].aiDone
                else: board[a].summary.len > board[b].summary.len
    let (winner, loser) = if aWins: (a, b) else: (b, a)
    let winnerKey = headlineKey(board[winner])
    let loserKey = headlineKey(board[loser])
    for k in 0 ..< board.len:
      if k != winner and (k == loser or board[k].clusterOf == loserKey): board[k].clusterOf = winnerKey
    board[winner].clusterOf = ""
    inc result
