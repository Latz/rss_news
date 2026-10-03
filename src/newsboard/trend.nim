## Score history of stories, to show a "rising" indicator: a story whose effective score went up
## by MinRise points within the last TrendWindowSeconds is trending. Samples are keyed by the
## headlineKey of the lead article and persisted in trend.json, so the trend survives a restart.

import std/[json, os, tables, times]
import ./atomicwrite, ./config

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

proc isRising*(history: ScoreHistory, key: string, currentScore: int, now: Time = getTime()): bool =
  ## True when the current score is at least MinRise above the lowest score seen in the window.
  if not history.hasKey(key): return false
  let windowStart = now.toUnix() - TrendWindowSeconds
  var lowest = currentScore
  for sample in history[key]:
    if sample.time >= windowStart: lowest = min(lowest, sample.score)
  currentScore - lowest >= MinRise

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
