## The apps that have registered, shared between the pipe threads (write) and the scheduler (read).
## What each app *wants* (its feeds) lives in feedstore.nim; this table holds who the app is, where
## its database goes ("" = none: the app pulls with `articles`), and the identity needed to write there.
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
  MaxMaxInterval* = 7 * 24 * 60   ## longest max_interval_minutes a client may ask for (0 = the 1-day default)
  DeliverRetrySec = 300

type
  AppEntry = object
    appId, workDir, feedsFile, ownerSid: string
    intervalMin, maxIntervalMin, maxAgeDays: int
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

proc closeToken(handle: HANDLE) =
  if handle != 0: discard CloseHandle(handle)

proc captureClientToken*(pipe: HANDLE): HANDLE =
  ## The connected pipe client's identity as a reusable impersonation token, 0 on failure.
  if ImpersonateNamedPipeClient(pipe) == 0: return 0
  defer: discard RevertToSelf()
  var threadToken: HANDLE
  if OpenThreadToken(GetCurrentThread(), TOKEN_DUPLICATE or TOKEN_QUERY or TOKEN_IMPERSONATE, TRUE, addr threadToken) == 0:
    return 0
  defer: discard CloseHandle(threadToken)
  var duplicatedToken: HANDLE
  if DuplicateTokenEx(threadToken, MAXIMUM_ALLOWED, nil, securityImpersonation, tokenImpersonation, addr duplicatedToken) == 0:
    return 0
  duplicatedToken

proc tokenSidHex*(token: HANDLE): string =
  ## The token user's SID as hex (stable, comparable, storable); "" on failure.
  var neededBytes: DWORD
  discard GetTokenInformation(token, tokenUser, nil, 0, addr neededBytes)
  if neededBytes == 0: return ""
  var tokenInfoBuffer = newString(int(neededBytes))
  if GetTokenInformation(token, tokenUser, addr tokenInfoBuffer[0], neededBytes, addr neededBytes) == 0: return ""
  let sid = cast[ptr TOKEN_USER](addr tokenInfoBuffer[0]).User.Sid
  let sidLength = int(GetLengthSid(sid))
  let sidBytes = cast[ptr UncheckedArray[byte]](sid)
  for byteIndex in 0 ..< sidLength: result.add toHex(sidBytes[byteIndex], 2)

proc tokenIsAdmin*(token: HANDLE): bool =
  ## true if the token carries an enabled Administrators group: an elevated admin, not the filtered token of an
  ## admin who has not passed UAC.
  var sidBytes: array[68, byte]   # SECURITY_MAX_SID_SIZE
  var sidSize = DWORD(sidBytes.len)
  if CreateWellKnownSid(winBuiltinAdministratorsSid, nil, addr sidBytes[0], addr sidSize) == 0: return false
  var isMember: WINBOOL
  CheckTokenMembership(token, addr sidBytes[0], addr isMember) != 0 and isMember != 0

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
  var appsJson = newJArray()
  locked:
    for app in apps.values:
      appsJson.add %*{"app_id": app.appId, "work_dir": app.workDir, "feeds_file": app.feedsFile,
                      "interval_minutes": app.intervalMin, "max_interval_minutes": app.maxIntervalMin, "max_age_days": app.maxAgeDays, "owner_sid": app.ownerSid}
  try:
    createDir(dataDir())
    writeFileAtomic(registryPath(), (%*{"apps": appsJson}).pretty)
  except CatchableError as failure:
    logLine("registry save failed: " & failure.msg)

proc loadRegistry*() =
  ## Restores registrations as token-less entries (see the module comment).
  let path = registryPath()
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    if root.kind != JObject or not root.hasKey("apps") or root["apps"].kind != JArray: return
    locked:
      for appJson in root["apps"]:
        if appJson.kind != JObject: continue
        var entry = AppEntry(intervalMin: 15, maxAgeDays: 14, lastStatus: "restored; delivery waits for the app to register again")
        appJson.strField("app_id", entry.appId); appJson.strField("work_dir", entry.workDir); appJson.strField("feeds_file", entry.feedsFile)
        appJson.strField("owner_sid", entry.ownerSid)
        appJson.intField("interval_minutes", entry.intervalMin, MinInterval, MaxInterval)
        appJson.intField("max_interval_minutes", entry.maxIntervalMin, 0, MaxMaxInterval)
        appJson.intField("max_age_days", entry.maxAgeDays, 1, 365)
        if entry.appId.len > 0: apps[entry.appId] = entry
    logLine("restored " & $apps.len & " registration(s)")
  except CatchableError as failure:
    logLine("registry load failed: " & failure.msg)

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
  var neededBytes: DWORD
  discard GetTokenInformation(token, tokenUser, nil, 0, addr neededBytes)
  if neededBytes == 0: return ""
  var tokenInfoBuffer = newString(int(neededBytes))
  if GetTokenInformation(token, tokenUser, addr tokenInfoBuffer[0], neededBytes, addr neededBytes) == 0: return ""
  var sidString: LPWSTR
  if ConvertSidToStringSidW(cast[ptr TOKEN_USER](addr tokenInfoBuffer[0]).User.Sid, addr sidString) == 0: return ""
  result = $sidString
  discard LocalFree(cast[HLOCAL](sidString))

proc createNotifyEvent(appId: string, token: HANDLE): HANDLE =
  ## Auto-reset event the app may wait on (SYNCHRONIZE only: it can neither set nor reset it). 0 on failure.
  let sid = tokenSidString(token)
  if sid.len == 0: return 0
  var securityDescriptor: PSECURITY_DESCRIPTOR
  let sddl = "D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;0x00100000;;;" & sid & ")"
  if ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, 1, addr securityDescriptor, nil) == 0: return 0
  defer: discard LocalFree(cast[HLOCAL](securityDescriptor))
  var securityAttributes = SECURITY_ATTRIBUTES(nLength: DWORD(sizeof(SECURITY_ATTRIBUTES)), lpSecurityDescriptor: securityDescriptor, bInheritHandle: FALSE)
  result = CreateEventW(addr securityAttributes, FALSE, FALSE, notifyEventName(appId))

proc register*(appId, workDir, feedsFile, ownerSid: string, intervalMin, maxIntervalMin, maxAgeDays: int, token: HANDLE,
               notify = false): string =
  ## Takes ownership of `token`. The app is brought up to date as soon as the scheduler gets to it.
  ## Returns the name of the notification event ("" when the app did not ask for one or it could not be created).
  var createdEvent: HANDLE = 0
  if notify:
    # Re-register keeps the existing event: opening it again by name needs more than its DACL gives a non-SYSTEM daemon.
    locked:
      if appId in apps and apps[appId].ownerSid == ownerSid:
        swap(createdEvent, apps[appId].notifyEvent)
    if createdEvent == 0: createdEvent = createNotifyEvent(appId, token)
    if createdEvent == 0: logLine("cannot create the notification event for " & appId & ", error " & $GetLastError())
    else: result = notifyEventName(appId)
  locked:
    if appId in apps:
      closeToken(apps[appId].token)
      closeToken(apps[appId].notifyEvent)
    apps[appId] = AppEntry(appId: appId, workDir: workDir, feedsFile: feedsFile, ownerSid: ownerSid,
                           intervalMin: intervalMin, maxIntervalMin: maxIntervalMin, maxAgeDays: maxAgeDays, token: token, notifyEvent: createdEvent,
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

proc hasFileSink*(appId: string): bool =
  ## The app registered a work_dir: the daemon copies its articles into <work_dir>\feeds.db (else it pulls them).
  locked:
    result = appId in apps and apps[appId].workDir.len > 0

proc defaults*(appId: string): tuple[intervalMin, maxIntervalMin: int, ok: bool] =
  locked:
    if appId in apps: result = (apps[appId].intervalMin, apps[appId].maxIntervalMin, true)

proc scheduleDeliver*(appId = "") =
  ## Marks the app (all apps for "") as possibly behind the store and wakes the scheduler.
  locked:
    for app in apps.mvalues:
      if appId.len == 0 or app.appId == appId:
        app.deliverPending = true
        app.deliverAt = getTime()
  discard SetEvent(wakeEvent)

proc requestRefresh*(appId: string): int =
  ## Makes the app's feeds (all when empty) due now, ignoring backoff; returns how many apps matched.
  locked:
    for app in apps.values:
      if appId.len == 0 or app.appId == appId: inc result
  if result > 0:
    discard storeForce(appId)
    scheduleDeliver(appId)

proc closeAllTokens*() =
  locked:
    for app in apps.mvalues:
      closeToken(app.token)
      app.token = 0
      closeToken(app.notifyEvent)
      app.notifyEvent = 0

# -- Scheduler side ------------------------------------------------------------------------

proc maxAgeSeconds*(): int =
  ## The loosest age limit of any registered app: nothing an app would still show is dropped at fetch time.
  result = 14 * 86400
  locked:
    for app in apps.values: result = max(result, app.maxAgeDays * 86400)

proc seenKeepSec*(): int64 =
  ## How long the store keeps its dedup memory: past the loosest age window any app fetches (+30 days), at least 60 days.
  max(60'i64 * 86400, int64(maxAgeSeconds()) + 30 * 86400)

proc nextDeliverMs*(): int64 =
  ## Milliseconds until the earliest pending delivery (0 = now), -1 = none.
  result = -1
  locked:
    let nowTime = getTime()
    for app in apps.values:
      if app.token == 0 or app.running or not app.deliverPending: continue
      let msUntilDelivery = max(0'i64, (app.deliverAt - nowTime).inMilliseconds)
      if result < 0 or msUntilDelivery < result: result = msUntilDelivery

proc takeDeliver*(snapshot: var AppSnapshot): bool =
  ## Claims a due app that has a token.
  locked:
    let nowTime = getTime()
    for app in apps.mvalues:
      if app.token == 0 or app.running or not app.deliverPending or app.deliverAt > nowTime: continue
      var duplicatedToken: HANDLE
      if DuplicateHandle(GetCurrentProcess(), app.token, GetCurrentProcess(), addr duplicatedToken, 0, FALSE,
                         DUPLICATE_SAME_ACCESS) == 0:
        app.lastStatus = "token duplication failed"
        app.deliverAt = nowTime + initDuration(seconds = DeliverRetrySec)
        continue
      var duplicatedEvent: HANDLE = 0
      if app.notifyEvent != 0:
        if DuplicateHandle(GetCurrentProcess(), app.notifyEvent, GetCurrentProcess(), addr duplicatedEvent, 0, FALSE,
                           DUPLICATE_SAME_ACCESS) == 0: duplicatedEvent = 0
      app.running = true
      app.deliverPending = false
      snapshot = AppSnapshot(appId: app.appId, workDir: app.workDir, token: duplicatedToken, notifyEvent: duplicatedEvent)
      return true

proc finishDeliver*(appId, status: string, newCount: int, retry: bool) =
  locked:
    if appId in apps:
      template app: untyped = apps[appId]
      app.running = false
      app.lastRun = getTime()
      app.lastStatus = status
      app.lastNew = newCount
      if retry:
        app.deliverPending = true
        app.deliverAt = app.lastRun + initDuration(seconds = DeliverRetrySec)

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
  var appsJson = newJArray()
  var rows: seq[tuple[id: string, node: JsonNode]]
  locked:
    for app in apps.values:
      if app.ownerSid != ownerSid or (appId.len > 0 and app.appId != appId): continue
      rows.add (app.appId, %*{"app_id": app.appId, "work_dir": app.workDir, "interval_minutes": app.intervalMin,
                 "max_interval_minutes": app.maxIntervalMin, "authorized": app.token != 0, "running": app.running,
                 "last_run": (if app.lastRun.toUnix > 0: app.lastRun.utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'") else: ""),
                 "last_status": app.lastStatus, "last_new": app.lastNew})
  for (id, node) in rows:
    let cursor = storeCursor(id)
    node["feeds"] = %storeSubCount(id)
    node["delivered_up_to"] = %cursor.delivered
    node["acked_up_to"] = %cursor.acked
    node["unacked"] = %cursor.unacked
    appsJson.add node
  appsJson
