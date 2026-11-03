## Prioritisation without the AI, for stories the AI has not rated (AI off, unreachable, or the story
## is still waiting for its rating):
##  - an InterestProfile built from the reader's own behaviour (clicks, saves, dismissals): which title
##    words and which sources he reads or hides, with the same recency weighting as the click statistics;
##  - a RatingModel learned from the AI's earlier ratings on the board: how highly the AI tends to rate a
##    source or a title word, shrunk towards the mean so a few samples cannot dominate.
## Both are pure and rebuilt in memory from data the app keeps anyway (clicks.json, signals.json, the
## article cache); nothing new is stored. layout.selectView combines them with the mention x freshness score.

import std/[tables, times, math]
import ./model, ./dedup, ./store

const
  DefaultBase* = 4.0            # base score of an unrated story when nothing has been learned yet
  MinInterestEvents* = 5        # fewer clicks / saves / dismissals than this: no personal bonus
  MaxInterestBonus* = 2         # points up or down
  SaveEventWeight = 2.0         # a saved story counts twice a click
  DismissEventWeight = -1.5     # a dismissed one counts against
  MinTrainSamples* = 15         # AI-rated stories needed before the learned model is used
  MinWordSamples = 3            # a title word needs this many rated stories to be learned
  Shrinkage = 5.0               # offset = sum of deviations / (count + Shrinkage)
  MaxModelScore = 8.0

type
  InterestProfile* = object
    words*: Table[string, float]     # title word -> recency-weighted affinity (negative = avoided)
    sources*: Table[string, float]   # feed name -> the same
    events*: int                     # clicks + signals the profile was built from

  RatingModel* = object
    mean*: float                     # mean raw AI score of the training stories
    samples*: int
    sourceOffset*: Table[string, float]
    wordOffset*: Table[string, float]

# -- interest profile --------------------------------------------------------------

proc learn(profile: var InterestProfile, title, source: string, weight: float) =
  for word in normalizedWords(title):
    profile.words[word] = profile.words.getOrDefault(word) + weight
  if source.len > 0:
    profile.sources[source] = profile.sources.getOrDefault(source) + weight

proc buildInterest*(clicks: seq[ClickEntry], signals: seq[SignalEntry], now: Time = getTime()): InterestProfile =
  ## Words and sources of clicked (+1), saved (+2) and dismissed (-1.5) stories, each weighted by recency.
  let nowUnix = now.toUnix()
  for click in clicks:
    result.learn(click.title, click.source, clickWeight(click.time, nowUnix))
  for signal in signals:
    let kindWeight = if signal.kind == skSave: SaveEventWeight else: DismissEventWeight
    result.learn(signal.title, signal.source, kindWeight * clickWeight(signal.time, nowUnix))
  result.events = clicks.len + signals.len

proc interestBonus*(profile: InterestProfile, headline: Headline): int =
  ## -MaxInterestBonus..+MaxInterestBonus: how well the story fits what the reader reads (or hides).
  ## 0 until the profile has MinInterestEvents events.
  if profile.events < MinInterestEvents: return 0
  var sum = 0.0
  var known = 0
  for word in normalizedWords(headline.title):
    if profile.words.hasKey(word):
      sum += tanh(profile.words[word])   # saturating: one fresh click ~0.76, many clicks ~1, one dismissal ~-0.9
      inc known
  let wordPart = if known == 0: 0.0 else: sum / known.float * min(1.0, known.float / 3)   # few known words: weaker
  let sourcePart = tanh(profile.sources.getOrDefault(headline.feedTitle) / 2)
  let affinity = clamp(0.7 * wordPart + 0.3 * sourcePart, -1.0, 1.0)
  int(round(affinity * MaxInterestBonus.float))

# -- model learned from the AI's ratings ---------------------------------------------

proc trainRatingModel*(board: seq[Headline]): RatingModel =
  ## From the stories the AI rated (raw score 1..10): mean, and per source / per title word the shrunk
  ## mean deviation from it. Fewer than MinTrainSamples stories: an empty model (predictBase = DefaultBase).
  template isTrainable(headline: Headline): bool =
    headline.aiDone and headline.score > 0 and headline.contentType != "sponsored"
  for headline in board:
    if headline.isTrainable: result.samples += 1; result.mean += headline.score.float
  if result.samples < MinTrainSamples: return RatingModel()
  result.mean /= result.samples.float
  # one table per key kind (sum of deviations, count): half the hashing of separate sum / count tables
  var sources = initTable[string, (float, int)]()
  var words = initTable[string, (float, int)](4096)
  for headline in board:
    if not headline.isTrainable: continue
    let deviation = headline.score.float - result.mean
    if headline.feedTitle.len > 0:
      let entry = addr sources.mgetOrPut(headline.feedTitle, (0.0, 0))
      entry[0] += deviation; entry[1] += 1
    let titleWords = normalizedWords(headline.title)
    for index, word in titleWords:
      if word in titleWords.toOpenArray(0, index - 1): continue   # each word once per story (titles are short)
      let entry = addr words.mgetOrPut(word, (0.0, 0))
      entry[0] += deviation; entry[1] += 1
  for source, (sum, count) in sources:
    result.sourceOffset[source] = sum / (count.float + Shrinkage)
  for word, (sum, count) in words:
    if count >= MinWordSamples: result.wordOffset[word] = sum / (count.float + Shrinkage)

proc trainRatingModel*(samples: seq[RatingSample]): RatingModel =
  ## The same from the stored rating history (store.recordRatings), which outlives the board.
  var rated: seq[Headline]
  for sample in samples:
    rated.add Headline(title: sample.title, feedTitle: sample.source, score: sample.score, aiDone: true)
  trainRatingModel(rated)

proc predictBase*(model: RatingModel, headline: Headline): float =
  ## The base score of an unrated story: DefaultBase moved by how much higher or lower than average the AI
  ## rated its source and title words (1..MaxModelScore); DefaultBase while the model is untrained.
  ## Centred on DefaultBase, not on the AI's mean: the mean (~5) plus the other bonuses pushed many stories
  ## to the fallback ceiling, where ties fall back to newest-first (tools/rankbench.nim: 0.81 -> 0.89).
  if model.samples < MinTrainSamples: return DefaultBase
  var wordSum = 0.0
  var known = 0
  for word in normalizedWords(headline.title):
    if model.wordOffset.hasKey(word):
      wordSum += model.wordOffset[word]
      inc known
  let wordPart = if known == 0: 0.0 else: wordSum / known.float
  clamp(DefaultBase + model.sourceOffset.getOrDefault(headline.feedTitle) + wordPart, 1.0, MaxModelScore)
