## The apps that have registered, shared between the pipe threads (write) and the scheduler (read).
## What each app *wants* (its feeds) lives in feedstore.nim; this table holds who the app is, where
## its database goes, and the identity needed to write there.
##
## Security: the service runs as LocalSystem but paths and requests come from unprivileged users.
##  * Each registration captures the client's impersonation token from the pipe; every file the daemon
##    touches inside the app's work_dir is accessed while impersonating it, so a client can only make
##    the daemon reach what it could reach itself.
##  * The registering user's SID owns the app_id; later requests for that app_id from anybody else are
##    refused (no unsubscribing, acking or listing of someone else's app).
## A token lives as long as the client's logon session, so apps re-register on start. Entries restored
## from registry.json have no token: fetching for their feeds continues, delivery waits until they
## register again.
import std/[json, tables, locks, times, os, strutils]
import winim/lean
import feedcore/[atomicwrite, jsonfields]
import ./[common, feedstore]

const
  MinInterval* = 1
  MaxInterval* = 24 * 60
  DeliverRetrySec = 300

type
  AppEntry = object
    appId, workDir, feedsFile, ownerSid: string
    intervalMin, maxAgeDays: int
    token: HANDLE          ## impersonation token, 0 = restored from disk, awaiting re-registration
    notifyEvent: HANDLE    ## signalled after each delivery, 0 = the app did not ask for it (never persisted)
    deliverPending: bool  ## the app may be behind the store: deliver when deliverAt has passed
    deliverAt: Time
    running: bool
    lastRun: Time
    lastStatus: string
    lastNew: int

  AppSnapshot* = object
    ## What the scheduler needs to deliver to one app; `token` is a private duplicate the caller must close.
    appId*, workDir*: string
    token*: HANDLE
    notifyEvent*: HANDLE   ## private duplicate (or 0) the caller must close

  Owner* = enum oUnknown, oYou, oSomeoneElse

var
  regLock: Lock
  apps: Table[string, AppEntry]

regLock.initLock()

template locked(body: untyped) =
  {.cast(gcsafe).}:
    withLock regLock:
      body

# -- Identity ------------------------------------------------------------------------

proc closeToken(t: HANDLE) =
  if t != 0: discard CloseHandle(t)

proc captureClientToken*(pipe: HANDLE): HANDLE =
  ## The connected pipe client's identity as a reusable impersonation token, 0 on failure.
  if ImpersonateNamedPipeClient(pipe) == 0: return 0
  defer: discard RevertToSelf()
  var thr: HANDLE
  if OpenThreadToken(GetCurrentThread(), TOKEN_DUPLICATE or TOKEN_QUERY or TOKEN_IMPERSONATE, TRUE, addr thr) == 0:
    return 0
  defer: discard CloseHandle(thr)
  var dup: HANDLE
  if DuplicateTokenEx(thr, MAXIMUM_ALLOWED, nil, securityImpersonation, tokenImpersonation, addr dup) == 0:
    return 0
  dup

proc tokenSidHex*(token: HANDLE): string =
  ## The token user's SID as hex (stable, comparable, storable); "" on failure.
  var need: DWORD
  discard GetTokenInformation(token, tokenUser, nil, 0, addr need)
  if need == 0: return ""
  var buf = newString(int(need))
  if GetTokenInformation(token, tokenUser, addr buf[0], need, addr need) == 0: return ""
  let sid = cast[ptr TOKEN_USER](addr buf[0]).User.Sid
  let n = int(GetLengthSid(sid))
  let bytes = cast[ptr UncheckedArray[byte]](sid)
  for i in 0 ..< n: result.add toHex(bytes[i], 2)

proc impersonate*(token: HANDLE): bool = SetThreadToken(nil, token) != 0
proc revert*() = discard SetThreadToken(nil, 0)

proc ownerOf*(appId, sid: string): Owner =
  locked:
    if appId notin apps: result = oUnknown
    elif apps[appId].ownerSid == sid: result = oYou
    else: result = oSomeoneElse

# -- Persistence -----------------------------------------------------------------------

proc registryPath(): string = dataDir() / "registry.json"

proc saveRegistry*() =
  ## Atomic write of every registration (without tokens) to registry.json.
  var arr = newJArray()
  locked:
    for a in apps.values:
      arr.add %*{"app_id": a.appId, "work_dir": a.workDir, "feeds_file": a.feedsFile,
                 "interval_minutes": a.intervalMin, "max_age_days": a.maxAgeDays, "owner_sid": a.ownerSid}
  try:
    createDir(dataDir())
    writeFileAtomic(registryPath(), (%*{"apps": arr}).pretty)
  except CatchableError as e:
    logLine("registry save failed: " & e.msg)

proc loadRegistry*() =
  ## Restores registrations as token-less entries (see the module comment).
  let path = registryPath()
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    if root.kind != JObject or not root.hasKey("apps") or root["apps"].kind != JArray: return
    locked:
      for n in root["apps"]:
        if n.kind != JObject: continue
        var e = AppEntry(intervalMin: 15, maxAgeDays: 14, lastStatus: "restored; delivery waits for the app to register again")
        n.strField("app_id", e.appId); n.strField("work_dir", e.workDir); n.strField("feeds_file", e.feedsFile)
        n.strField("owner_sid", e.ownerSid)
        n.intField("interval_minutes", e.intervalMin, MinInterval, MaxInterval)
        n.intField("max_age_days", e.maxAgeDays, 1, 365)
        if e.appId.len > 0: apps[e.appId] = e
    logLine("restored " & $apps.len & " registration(s)")
  except CatchableError as e:
    logLine("registry load failed: " & e.msg)

# -- Mutations (pipe threads) --------------------------------------------------------------

proc ConvertSidToStringSidW(sid: PSID, str: ptr LPWSTR): WINBOOL
  {.stdcall, dynlib: "advapi32.dll", importc.}
proc ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl: LPCWSTR, revision: DWORD,
    sd: ptr PSECURITY_DESCRIPTOR, size: ptr ULONG): WINBOOL
  {.stdcall, dynlib: "advapi32.dll", importc.}

proc notifyEventName*(appId: string): string =
  ## Services create objects in the global namespace; the console mode (tests) lives in the user's session.
  let pipe = pipeName()
  (if consoleMode: "Local\\" else: "Global\\") & "FeedDaemon." & pipe[pipe.rfind('\\') + 1 .. ^1] & "." & appId

proc tokenSidString(token: HANDLE): string =
  var need: DWORD
  discard GetTokenInformation(token, tokenUser, nil, 0, addr need)
  if need == 0: return ""
  var buf = newString(int(need))
  if GetTokenInformation(token, tokenUser, addr buf[0], need, addr need) == 0: return ""
  var s: LPWSTR
  if ConvertSidToStringSidW(cast[ptr TOKEN_USER](addr buf[0]).User.Sid, addr s) == 0: return ""
  result = $s
  discard LocalFree(cast[HLOCAL](s))

proc createNotifyEvent(appId: string, token: HANDLE): HANDLE =
  ## Auto-reset event the app may wait on (SYNCHRONIZE only: it can neither set nor reset it). 0 on failure.
  let sid = tokenSidString(token)
  if sid.len == 0: return 0
  var sd: PSECURITY_DESCRIPTOR
  let sddl = "D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;0x00100000;;;" & sid & ")"
  if ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, 1, addr sd, nil) == 0: return 0
  defer: discard LocalFree(cast[HLOCAL](sd))
  var sa = SECURITY_ATTRIBUTES(nLength: DWORD(sizeof(SECURITY_ATTRIBUTES)), lpSecurityDescriptor: sd, bInheritHandle: FALSE)
  result = CreateEventW(addr sa, FALSE, FALSE, notifyEventName(appId))

proc register*(appId, workDir, feedsFile, ownerSid: string, intervalMin, maxAgeDays: int, token: HANDLE,
               notify = false): string =
  ## Takes ownership of `token`. The app is brought up to date as soon as the scheduler gets to it.
  ## Returns the name of the notification event ("" when the app did not ask for one or it could not be created).
  var ev: HANDLE = 0
  if notify:
    ev = createNotifyEvent(appId, token)
    if ev == 0: logLine("cannot create the notification event for " & appId & ", error " & $GetLastError())
    else: result = notifyEventName(appId)
  locked:
    if appId in apps:
      closeToken(apps[appId].token)
      closeToken(apps[appId].notifyEvent)
    apps[appId] = AppEntry(appId: appId, workDir: workDir, feedsFile: feedsFile, ownerSid: ownerSid,
                           intervalMin: intervalMin, maxAgeDays: maxAgeDays, token: token, notifyEvent: ev,
                           deliverPending: true, deliverAt: getTime(), lastStatus: "registered")
  saveRegistry()
  discard SetEvent(wakeEvent)

proc unregister*(appId: string): bool =
  locked:
    if appId in apps:
      closeToken(apps[appId].token)
      closeToken(apps[appId].notifyEvent)
      apps.del(appId)
      result = true
  if result:
    storeRemoveApp(appId)
    saveRegistry()
    discard SetEvent(wakeEvent)

proc defaults*(appId: string): tuple[intervalMin: int, ok: bool] =
  locked:
    if appId in apps: result = (apps[appId].intervalMin, true)

proc scheduleDeliver*(appId = "") =
  ## Marks the app (all apps for "") as possibly behind the store and wakes the scheduler.
  locked:
    for a in apps.mvalues:
      if appId.len == 0 or a.appId == appId:
        a.deliverPending = true
        a.deliverAt = getTime()
  discard SetEvent(wakeEvent)

proc requestRefresh*(appId: string): int =
  ## Makes the app's feeds (all when empty) due now, ignoring backoff; returns how many apps matched.
  locked:
    for a in apps.values:
      if appId.len == 0 or a.appId == appId: inc result
  if result > 0:
    discard storeForce(appId)
    scheduleDeliver(appId)

proc closeAllTokens*() =
  locked:
    for a in apps.mvalues:
      closeToken(a.token)
      a.token = 0
      closeToken(a.notifyEvent)
      a.notifyEvent = 0

# -- Scheduler side ------------------------------------------------------------------------

proc maxAgeSeconds*(): int =
  ## The loosest age limit of any registered app: nothing an app would still show is dropped at fetch time.
  result = 14 * 86400
  locked:
    for a in apps.values: result = max(result, a.maxAgeDays * 86400)

proc nextDeliverMs*(): int64 =
  ## Milliseconds until the earliest pending delivery (0 = now), -1 = none.
  result = -1
  locked:
    let t = getTime()
    for a in apps.values:
      if a.token == 0 or a.running or not a.deliverPending: continue
      let ms = max(0'i64, (a.deliverAt - t).inMilliseconds)
      if result < 0 or ms < result: result = ms

proc takeDeliver*(snap: var AppSnapshot): bool =
  ## Claims a due app that has a token.
  locked:
    let t = getTime()
    for a in apps.mvalues:
      if a.token == 0 or a.running or not a.deliverPending or a.deliverAt > t: continue
      var dup: HANDLE
      if DuplicateHandle(GetCurrentProcess(), a.token, GetCurrentProcess(), addr dup, 0, FALSE,
                         DUPLICATE_SAME_ACCESS) == 0:
        a.lastStatus = "token duplication failed"
        a.deliverAt = t + initDuration(seconds = DeliverRetrySec)
        continue
      var evDup: HANDLE = 0
      if a.notifyEvent != 0:
        if DuplicateHandle(GetCurrentProcess(), a.notifyEvent, GetCurrentProcess(), addr evDup, 0, FALSE,
                           DUPLICATE_SAME_ACCESS) == 0: evDup = 0
      a.running = true
      a.deliverPending = false
      snap = AppSnapshot(appId: a.appId, workDir: a.workDir, token: dup, notifyEvent: evDup)
      return true

proc finishDeliver*(appId, status: string, newCount: int, retry: bool) =
  locked:
    if appId in apps:
      template a: untyped = apps[appId]
      a.running = false
      a.lastRun = getTime()
      a.lastStatus = status
      a.lastNew = newCount
      if retry:
        a.deliverPending = true
        a.deliverAt = a.lastRun + initDuration(seconds = DeliverRetrySec)

proc expireToken*(appId: string) =
  ## The client's logon session is gone: back to "delivery waits for re-registration".
  locked:
    if appId in apps:
      closeToken(apps[appId].token)
      apps[appId].token = 0
      apps[appId].deliverPending = false

# -- Introspection ---------------------------------------------------------------------------

proc statusJson*(appId, ownerSid: string): JsonNode =
  ## The caller's own apps (all of them for appId == "").
  var arr = newJArray()
  var rows: seq[tuple[id: string, node: JsonNode]]
  locked:
    for a in apps.values:
      if a.ownerSid != ownerSid or (appId.len > 0 and a.appId != appId): continue
      rows.add (a.appId, %*{"app_id": a.appId, "work_dir": a.workDir, "interval_minutes": a.intervalMin,
                 "authorized": a.token != 0, "running": a.running,
                 "last_run": (if a.lastRun.toUnix > 0: a.lastRun.utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'") else: ""),
                 "last_status": a.lastStatus, "last_new": a.lastNew})
  for (id, node) in rows:
    let c = storeCursor(id)
    node["feeds"] = %storeSubCount(id)
    node["delivered_up_to"] = %c.delivered
    node["acked_up_to"] = %c.acked
    node["unacked"] = %c.unacked
    arr.add node
  arr
