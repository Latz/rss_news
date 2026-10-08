## Registered apps and the bearer tokens that let remote clients act as one of them.
## Persisted in registry.json (mode 0600, it holds the tokens). Local clients on the Unix socket need
## no token: the socket itself is private to the user.
import std/[json, os, locks, tables, posix, strutils]
import ./common

const
  MinInterval* = 5
  MaxInterval* = 24 * 60
  DefaultInterval* = 15

var
  lock: Lock
  loaded = false
  apps: Table[string, int]       # app_id -> default interval (minutes)
  tokens: Table[string, string]  # token -> app_id
lock.initLock()

proc validAppId*(s: string): bool =
  if s.len < 1 or s.len > 32 or s[0] notin {'a'..'z'}: return false
  for c in s:
    if c notin {'a'..'z', '0'..'9', '_', '-'}: return false
  true

proc path(): string = dataDir() / "registry.json"

proc save() =
  {.cast(gcsafe).}:
    var a = newJObject()
    var t = newJObject()
    for k, v in apps: a[k] = %*{"interval_minutes": v}
    for k, v in tokens: t[k] = %v
    createDir(dataDir())
    let tmp = path() & ".tmp"
    writeFile(tmp, pretty(%*{"apps": a, "tokens": t}))
    discard chmod(tmp.cstring, 0o600)
    moveFile(tmp, path())

proc load() =
  {.cast(gcsafe).}:
    if loaded: return
    loaded = true
    try:
      let n = parseJson(readFile(path()))
      for k, v in n{"apps"}.pairs: apps[k] = v{"interval_minutes"}.getInt(DefaultInterval)
      for k, v in n{"tokens"}.pairs: tokens[k] = v.getStr()
    except CatchableError: discard

proc registerApp*(appId: string, interval: int) =
  withLock lock:
    load()
    apps[appId] = interval
    save()

proc unregisterApp*(appId: string): bool =
  ## Also revokes the app's tokens.
  withLock lock:
    load()
    result = appId in apps
    if result:
      apps.del appId
      var dead: seq[string]
      for t, id in tokens:
        if id == appId: dead.add t
      for t in dead: tokens.del t
      save()

proc appInterval*(appId: string): int =
  ## Default interval in minutes, -1 for an unknown app.
  withLock lock:
    load()
    result = apps.getOrDefault(appId, -1)

proc appIds*(): seq[string] =
  withLock lock:
    load()
    for k in apps.keys: result.add k

proc newToken(): string =
  var buf: array[24, byte]
  let f = open("/dev/urandom")
  defer: f.close()
  if f.readBytes(buf, 0, buf.len) != buf.len: raise newException(IOError, "no randomness")
  for b in buf: result.add toHex(int(b), 2).toLowerAscii()

proc createToken*(appId: string, interval = DefaultInterval): string =
  ## Registers the app if needed and returns a fresh token for it.
  result = newToken()
  withLock lock:
    load()
    if appId notin apps: apps[appId] = interval
    tokens[result] = appId
    save()

proc revokeTokens*(appId: string): int =
  withLock lock:
    load()
    var dead: seq[string]
    for t, id in tokens:
      if id == appId: dead.add t
    for t in dead: tokens.del t
    if dead.len > 0: save()
    result = dead.len

proc appForToken*(token: string): string =
  ## "" for an unknown token.
  withLock lock:
    load()
    result = tokens.getOrDefault(token, "")
