## Score history of stories, to show a "rising" indicator: a story whose effective score went up
## by MinRise points within the last TrendWindowSeconds is trending. Samples are keyed by the
## headlineKey of the lead article and persisted in trend.json, so the trend survives a restart.

import std/[json, os, tables, times]
import feedcore/atomicwrite
import ./config

const
  TrendWindowSeconds* = 3 * 3600
  MinRise*            = 2
  MinSampleGapSeconds = 30 * 60   # an unchanged score is re-sampled at most this often
  MaxSamplesPerStory  = 24
  KeepSeconds         = 12 * 3600 # stories not seen for this long are forgotten

type
  ScoreSample* = object
    time*: int64    # unix seconds
    score*: int     # effective score at that time

  ScoreHistory* = Table[string, seq[ScoreSample]]

proc trendFile*(): string = dataDir() / "trend.json"

proc recordScores*(history: var ScoreHistory, scores: seq[tuple[key: string, score: int]],
                   now: Time = getTime()) =
  ## Adds a sample per story when its score changed (or the last sample is old), then forgets
  ## stories that have not been recorded for KeepSeconds.
  let nowUnix = now.toUnix()
  for entry in scores:
    var samples = history.getOrDefault(entry.key)
    if samples.len == 0 or samples[^1].score != entry.score or nowUnix - samples[^1].time >= MinSampleGapSeconds:
      samples.add(ScoreSample(time: nowUnix, score: entry.score))
      if samples.len > MaxSamplesPerStory: samples.delete(0)
      history[entry.key] = samples
  var forgotten: seq[string]
  for key, samples in history:
    if samples.len == 0 or nowUnix - samples[^1].time > KeepSeconds: forgotten.add(key)
  for key in forgotten: history.del(key)

proc windowLow(history: ScoreHistory, key: string, currentScore: int, now: Time): tuple[lowest: int, since: int64] =
  ## Lowest score of the story within the window and when it was last seen (since = 0: only the current score).
  result = (lowest: currentScore, since: 0'i64)
  if not history.hasKey(key): return
  let windowStart = now.toUnix() - TrendWindowSeconds
  for sample in history[key]:
    if sample.time >= windowStart and sample.score <= result.lowest:
      result = (lowest: sample.score, since: sample.time)

proc isRising*(history: ScoreHistory, key: string, currentScore: int, now: Time = getTime()): bool =
  ## True when the current score is at least MinRise above the lowest score seen in the window.
  currentScore - windowLow(history, key, currentScore, now).lowest >= MinRise

proc trendExplanation*(history: ScoreHistory, key: string, currentScore: int, now: Time = getTime()): string =
  ## What the rising arrow means, with the real numbers ("" when the story is not rising).
  let (lowest, since) = windowLow(history, key, currentScore, now)
  if currentScore - lowest < MinRise: return ""
  let minutes = max(0, int((now.toUnix() - since) div 60))
  let ago = if minutes < 10: "seit wenigen Minuten"
            elif minutes < 60: "seit ca. " & $minutes & " Min"
            else: "seit ca. " & $((minutes + 30) div 60) & " Std"
  "Aufsteigend: Relevanz von " & $lowest & " auf " & $currentScore & " gestiegen (" & ago & ")."

proc parseTrend*(text: string): ScoreHistory =
  result = initTable[string, seq[ScoreSample]]()
  try:
    let root = parseJson(text)
    if root.kind != JObject: return
    for key, samplesNode in root:
      if samplesNode.kind != JArray: continue
      var samples: seq[ScoreSample]
      for pair in samplesNode:
        if pair.kind == JArray and pair.len == 2 and pair[0].kind == JInt and pair[1].kind == JInt:
          samples.add(ScoreSample(time: pair[0].getBiggestInt(), score: pair[1].getInt()))
      if samples.len > 0: result[key] = samples
  except CatchableError:
    result.clear()

proc loadTrend*(path: string = trendFile()): ScoreHistory =
  if fileExists(path):
    try: return parseTrend(readFile(path))
    except CatchableError: discard
  initTable[string, seq[ScoreSample]]()

proc saveTrend*(history: ScoreHistory, path: string = trendFile()) =
  createDir(path.parentDir)
  var root = newJObject()
  for key, samples in history:
    var samplesNode = newJArray()
    for sample in samples: samplesNode.add(%*[sample.time, sample.score])
    root[key] = samplesNode
  writeFileAtomic(path, $root)
