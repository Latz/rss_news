## Ledger of AI usage: tokens sent and received per provider and model, kept in `usage.json` next to settings.json.
## Whoever calls an AI reports the token counts of each answer through `addUsage`; the header shows the totals.
import std/[json, os, strutils]
import feedcore/[atomicwrite, jsonfields]
import ./config

type
  UsageEntry* = object
    provider*, model*: string
    inTokens*, outTokens*, calls*: int64

proc loadUsage*(): seq[UsageEntry] =
  let path = dataFile("usage.json")
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    if root.kind != JArray: return
    for j in root:
      if j.kind != JObject: continue
      var entry: UsageEntry
      j.strField("provider", entry.provider)
      j.strField("model", entry.model)
      entry.inTokens = j{"in"}.getBiggestInt(0)
      entry.outTokens = j{"out"}.getBiggestInt(0)
      entry.calls = j{"calls"}.getBiggestInt(0)
      if entry.provider.len > 0: result.add entry
  except CatchableError: discard

proc saveUsage*(usage: seq[UsageEntry]) =
  var arr = newJArray()
  for entry in usage:
    arr.add %*{"provider": entry.provider, "model": entry.model, "in": entry.inTokens, "out": entry.outTokens, "calls": entry.calls}
  try:
    createDir(dataFile("x").parentDir)
    writeFileAtomic(dataFile("usage.json"), arr.pretty)
  except CatchableError: discard

proc addUsage*(usage: var seq[UsageEntry], provider, model: string, inTokens, outTokens: int64) =
  ## Adds one answer's token counts and stores the ledger.
  for entry in usage.mitems:
    if entry.provider == provider and entry.model == model:
      entry.inTokens += inTokens; entry.outTokens += outTokens; inc entry.calls
      saveUsage(usage)
      return
  usage.add UsageEntry(provider: provider, model: model, inTokens: inTokens, outTokens: outTokens, calls: 1)
  saveUsage(usage)

proc totals*(usage: seq[UsageEntry], provider, model: string): UsageEntry =
  ## Sum for one provider and model.
  result = UsageEntry(provider: provider, model: model)
  for entry in usage:
    if entry.provider == provider and entry.model == model:
      result.inTokens += entry.inTokens; result.outTokens += entry.outTokens; result.calls += entry.calls

proc fmtTokens*(n: int64): string =
  if n < 1000: $n
  elif n < 1_000_000: formatFloat(float(n) / 1000, ffDecimal, 1) & "k"
  else: formatFloat(float(n) / 1_000_000, ffDecimal, 2) & "M"
