## Reading the apps' own files (always called while impersonating the app's user) and validating
## what clients send.
import std/[json, os, strutils]
import ./feedstore

const
  MaxFeedsPerApp* = 500
  MaxUrlLen = 2048

proc validFeedUrl*(url: string): bool =
  if url.len < 8 or url.len > MaxUrlLen: return false
  if not (url.startsWith("http://") or url.startsWith("https://")): return false
  for character in url:
    if character <= ' ' or character == '\x7f': return false
  true

proc specFromJson*(feedEntry: JsonNode, spec: var SubSpec): bool =
  ## A feed entry: a plain URL string, or {"url", "name", "enabled", "interval_minutes"}.
  ## false for malformed or disabled entries.
  spec = SubSpec()
  case feedEntry.kind
  of JString: spec.url = feedEntry.getStr()
  of JObject:
    if not feedEntry{"enabled"}.getBool(true): return false
    spec.url = feedEntry{"url"}.getStr()
    spec.name = feedEntry{"name"}.getStr()
    spec.intervalMin = feedEntry{"interval_minutes"}.getInt(0)
  else: return false
  validFeedUrl(spec.url)

proc loadFeedList*(path: string): seq[SubSpec] =
  ## EchoChamber's {"feeds":[...]}, or a bare array; raises on unreadable / malformed files.
  let root = parseJson(readFile(path))
  let list = if root.kind == JObject and root.hasKey("feeds"): root["feeds"] else: root
  if list.kind != JArray: raise newException(ValueError, "no feed list in " & path)
  for feedEntry in list:
    var spec: SubSpec
    if specFromJson(feedEntry, spec): result.add spec

proc readMaxAgeDays*(workDir: string): int =
  ## The app's own settings.json {"maxAgeDays": n} (EchoChamber's convention), else 14.
  result = 14
  try:
    let settingsJson = parseJson(readFile(workDir / "settings.json"))
    if settingsJson.kind == JObject: result = clamp(settingsJson{"maxAgeDays"}.getInt(result), 1, 365)
  except CatchableError: discard
