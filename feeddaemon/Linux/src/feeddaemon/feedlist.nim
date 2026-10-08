## Reading the apps' own files (always called while impersonating the app's user) and validating
## what clients send.
import std/[json, os, strutils]
import ./feedstore

const
  MaxFeedsPerApp* = 500
  MaxUrlLen = 2048

proc validFeedUrl*(u: string): bool =
  if u.len < 8 or u.len > MaxUrlLen: return false
  if not (u.startsWith("http://") or u.startsWith("https://")): return false
  for c in u:
    if c <= ' ' or c == '\x7f': return false
  true

proc specFromJson*(f: JsonNode, spec: var SubSpec): bool =
  ## A feed entry: a plain URL string, or {"url", "name", "enabled", "interval_minutes"}.
  ## false for malformed or disabled entries.
  spec = SubSpec()
  case f.kind
  of JString: spec.url = f.getStr()
  of JObject:
    if not f{"enabled"}.getBool(true): return false
    spec.url = f{"url"}.getStr()
    spec.name = f{"name"}.getStr()
    spec.intervalMin = f{"interval_minutes"}.getInt(0)
  else: return false
  validFeedUrl(spec.url)

proc loadFeedList*(path: string): seq[SubSpec] =
  ## EchoChamber's {"feeds":[...]}, or a bare array; raises on unreadable / malformed files.
  let root = parseJson(readFile(path))
  let list = if root.kind == JObject and root.hasKey("feeds"): root["feeds"] else: root
  if list.kind != JArray: raise newException(ValueError, "no feed list in " & path)
  for f in list:
    var s: SubSpec
    if specFromJson(f, s): result.add s

proc readMaxAgeDays*(workDir: string): int =
  ## The app's own settings.json {"maxAgeDays": n} (EchoChamber's convention), else 14.
  result = 14
  try:
    let n = parseJson(readFile(workDir / "settings.json"))
    if n.kind == JObject: result = clamp(n{"maxAgeDays"}.getInt(result), 1, 365)
  except CatchableError: discard
