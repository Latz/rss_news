## Registered apps and the bearer tokens that let remote clients act as one of them.
## Persisted in registry.json (mode 0600, it holds the tokens). Local clients on the Unix socket need
## no token: the socket itself is private to the user.
import std/[json, os, locks, tables, strutils]
import feedcore/atomicwrite
import ./common

const
  MinInterval* = 5
  MaxInterval* = 24 * 60
  MaxMaxInterval* = 7 * 24 * 60   ## longest max_interval_minutes a client may ask for (0 = the 1-day default)
  DefaultInterval* = 15

var
  registryLock: Lock
  loaded = false
  apps: Table[string, int]       # app_id -> default interval (minutes)
  appMaxIntervals: Table[string, int] # app_id -> default max backoff gap (minutes), absent/0 = 1 day
  tokens: Table[string, string]  # token -> app_id
registryLock.initLock()

proc validAppId*(candidate: string): bool =
  if candidate.len < 1 or candidate.len > 32 or candidate[0] notin {'a'..'z'}: return false
  for character in candidate:
    if character notin {'a'..'z', '0'..'9', '_', '-'}: return false
  true

const MonitorAppId* = "*"  ## token target that may read every app's status/feeds and trigger refresh, nothing else

proc validTokenTarget*(candidate: string): bool = candidate == MonitorAppId or validAppId(candidate)

proc registryPath(): string = dataDir() / "registry.json"

proc save() =
  {.cast(gcsafe).}:
    var appsJson = newJObject()
    var tokensJson = newJObject()
    for appId, intervalMinutes in apps: appsJson[appId] = %*{"interval_minutes": intervalMinutes, "max_interval_minutes": appMaxIntervals.getOrDefault(appId, 0)}
    for token, tokenAppId in tokens: tokensJson[token] = %tokenAppId
    createDir(dataDir())
    writeFileAtomic(registryPath(), pretty(%*{"apps": appsJson, "tokens": tokensJson}), private = true)

proc load() =
  {.cast(gcsafe).}:
    if loaded: return
    loaded = true
    try:
      let registryJson = parseJson(readFile(registryPath()))
      for entryKey, entryValue in registryJson{"apps"}.pairs: apps[entryKey] = entryValue{"interval_minutes"}.getInt(DefaultInterval)
      for entryKey, entryValue in registryJson{"apps"}.pairs: appMaxIntervals[entryKey] = clamp(entryValue{"max_interval_minutes"}.getInt(0), 0, MaxMaxInterval)
      for entryKey, entryValue in registryJson{"tokens"}.pairs: tokens[entryKey] = entryValue.getStr()
    except CatchableError as failure:
      if fileExists(registryPath()): logLine("registry load failed, apps and tokens are gone: " & failure.msg, lvError)

proc registerApp*(appId: string, intervalMinutes: int, maxIntervalMinutes = 0) =
  withLock registryLock:
    load()
    apps[appId] = intervalMinutes
    appMaxIntervals[appId] = maxIntervalMinutes
    save()

proc unregisterApp*(appId: string): bool =
  ## Also revokes the app's tokens.
  withLock registryLock:
    load()
    result = appId in apps
    if result:
      apps.del appId
      appMaxIntervals.del appId
      var revokedTokens: seq[string]
      for token, tokenAppId in tokens:
        if tokenAppId == appId: revokedTokens.add token
      for token in revokedTokens: tokens.del token
      save()

proc appInterval*(appId: string): int =
  ## Default interval in minutes, -1 for an unknown app.
  withLock registryLock:
    load()
    result = apps.getOrDefault(appId, -1)

proc appMaxInterval*(appId: string): int =
  ## Default maximum backoff gap in minutes (0 = the 1-day default).
  withLock registryLock:
    load()
    result = appMaxIntervals.getOrDefault(appId, 0)

proc appIds*(): seq[string] =
  withLock registryLock:
    load()
    for appId in apps.keys: result.add appId

proc newToken*(): string =
  ## 48 random hex characters (also the id of a pairing request).
  var randomBytes: array[24, byte]
  let randomFile = open("/dev/urandom")
  defer: randomFile.close()
  if randomFile.readBytes(randomBytes, 0, randomBytes.len) != randomBytes.len: raise newException(IOError, "no randomness")
  for randomByte in randomBytes: result.add toHex(int(randomByte), 2).toLowerAscii()

proc createToken*(appId: string, intervalMinutes = DefaultInterval): string =
  ## Registers the app if needed and returns a fresh token for it.
  result = newToken()
  withLock registryLock:
    load()
    if appId notin apps and appId != MonitorAppId: apps[appId] = intervalMinutes
    tokens[result] = appId
    save()

proc revokeTokens*(appId: string): int =
  withLock registryLock:
    load()
    var revokedTokens: seq[string]
    for token, tokenAppId in tokens:
      if tokenAppId == appId: revokedTokens.add token
    for token in revokedTokens: tokens.del token
    if revokedTokens.len > 0: save()
    result = revokedTokens.len

proc appForToken*(token: string): string =
  ## "" for an unknown token.
  withLock registryLock:
    load()
    result = tokens.getOrDefault(token, "")
