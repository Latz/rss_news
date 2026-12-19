## The AI response: JSON parsing (also salvaging truncated answers), merging the ratings into the board and choosing
## which articles still need a rating. Pure, no network.

import std/[json, strutils, sequtils, times, tables, sets, math]
import ../model, ../dedup
import ./[aitypes, aiprompt]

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

proc parseGroupResponse*(body: string): AiOutcome =
  ## Reads the grouping answer. No group at all is a valid answer.
  result.grouping = true
  try:
    let root = parseJson(body)
    if root.hasKey("error"):
      result.error = root["error"]{"message"}.getStr("API error").splitLines()[0]
      return
    let content = parseJson(unwrapJson(root["choices"][0]["message"]["content"].getStr()))
    for group in content["groups"]:
      result.groups.add(group.getElems().mapIt(it.getInt(0)))
    result.usage = parseUsage(root)
    result.ok = true
  except CatchableError as err:
    result.error = "bad response: " & err.msg.splitLines()[0]

proc groupCandidates*(board: seq[Headline], excluded: seq[string] = @[], now: Time = getTime()): seq[int] =
  ## Board indices of the story leads worth comparing: rated, visible, recent; newest first.
  for boardIndex, headline in board:
    if result.len >= MaxGroupTitles: break
    if headline.aiDone and headline.clusterOf.len == 0 and headline.contentType != "sponsored" and
       (now - headline.displayTime()).inSeconds <= KnownMaxAgeSecs and not isExcluded(headline, excluded):
      result.add(boardIndex)

proc applyGroups*(board: var seq[Headline], indices: seq[int], groups: seq[seq[int]]): int =
  ## `indices[i]` is the board index of id i+1 (-1 if gone). The best rated (then oldest) member leads;
  ## the others and their followers move under it. Returns the number of articles folded.
  for group in groups:
    var members: seq[int]
    for id in group:
      if id < 1 or id > indices.len: continue
      let member = indices[id - 1]
      if member >= 0 and board[member].clusterOf.len == 0 and member notin members: members.add(member)
    if members.len < 2: continue
    var lead = members[0]
    for member in members:
      if (board[member].score, -board[member].displayTime().toUnix()) > (board[lead].score, -board[lead].displayTime().toUnix()):
        lead = member
    let leadKey = headlineKey(board[lead])
    for member in members:
      if member == lead: continue
      let memberKey = headlineKey(board[member])
      for other in board.mitems:
        if other.clusterOf == memberKey: other.clusterOf = leadKey
      board[member].clusterOf = leadKey
      inc result

proc eligibleForAi*(headline: Headline, maxAgeHours: int, now: Time = getTime()): bool =
  ## Hard pre-filter: an article older than `maxAgeHours` is not worth a rating token (the
  ## time weighting sinks it anyway). 0 = no limit.
  maxAgeHours <= 0 or (now - headline.displayTime()).inSeconds <= maxAgeHours.int64 * 3600

proc pendingForAi*(board: seq[Headline], maxBatch: int, maxAgeHours: int = 0,
                   now: Time = getTime(), excluded: seq[string] = @[]): seq[int] =
  ## Board indices still worth sending: unrated, not out of retries, not folded into another
  ## story (clusterOf), not too old and not on the reader's exclusion list, newest first, capped at maxBatch.
  for boardIndex, headline in board:
    if not headline.aiDone and headline.aiTries < MaxAiTries and headline.clusterOf.len == 0 and eligibleForAi(headline, maxAgeHours, now) and
       not isExcluded(headline, excluded):
      result.add(boardIndex)
  # board is kept newest-first by the caller; just cap
  if result.len > maxBatch: result.setLen(maxBatch)
