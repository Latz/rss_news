## Reading the apps' own files (on Windows always called while impersonating the app's user) and validating
## what clients send. Shared by the Windows and the Linux daemon; included (not imported) because it needs the
## platform's dataDir(). The including module imports std/[json, os, strutils, uri, parseutils], ./common and feedstore.

const
  MaxFeedsPerApp* = 5000
  MaxUrlLen = 2048

proc isPrivateHost(host: string): bool =
  ## Literal loopback / private / link-local addresses and localhost: where the daemon (a service with its own
  ## network position) must not be steered by a client. Names that merely resolve to such addresses are not caught.
  let lowered = host.toLowerAscii()
  if lowered == "localhost" or lowered.endsWith(".localhost"): return true
  if ':' in lowered:   # IPv6 literal (parseUri drops the brackets)
    return lowered == "::1" or lowered == "::" or lowered.startsWith("fe8") or lowered.startsWith("fe9") or
           lowered.startsWith("fea") or lowered.startsWith("feb") or lowered.startsWith("fc") or lowered.startsWith("fd")
  let parts = lowered.split('.')
  if parts.len != 4: return false
  var octets: array[4, int]
  for index, part in parts:
    if part.len == 0 or part.len > 3 or parseInt(part, octets[index]) != part.len or octets[index] > 255: return false
  octets[0] in [0, 10, 127] or (octets[0] == 169 and octets[1] == 254) or (octets[0] == 172 and octets[1] in 16 .. 31) or
    (octets[0] == 192 and octets[1] == 168)

proc privateHostsAllowed(): bool =
  ## config.json {"allow_private_hosts": true}: the operator's own LAN / localhost feeds (RSS-Bridge, a home server).
  try: parseJson(readFile(dataDir() / "config.json")){"allow_private_hosts"}.getBool()
  except CatchableError: false

proc validFeedUrl*(url: string): bool =
  if url.len < 8 or url.len > MaxUrlLen: return false
  if not (url.startsWith("http://") or url.startsWith("https://")): return false
  for character in url:
    if character <= ' ' or character == '\x7f': return false
  if isPrivateHost(parseUri(url).hostname) and not privateHostsAllowed(): return false
  true

proc specFromJson*(feedEntry: JsonNode, spec: var SubSpec): bool =
  ## A feed entry: a plain URL string, or {"url", "name", "enabled", "interval_minutes", "max_interval_minutes"}.
  ## false for malformed or disabled entries.
  spec = SubSpec()
  case feedEntry.kind
  of JString: spec.url = feedEntry.getStr()
  of JObject:
    if not feedEntry{"enabled"}.getBool(true): return false
    spec.url = feedEntry{"url"}.getStr()
    spec.name = feedEntry{"name"}.getStr()
    spec.intervalMin = feedEntry{"interval_minutes"}.getInt(0)
    spec.maxIntervalMin = feedEntry{"max_interval_minutes"}.getInt(0)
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
