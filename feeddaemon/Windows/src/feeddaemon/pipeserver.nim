## Named-pipe JSON-RPC server: a small pool of threads, each owning one pipe instance at a time and
## blocked in WaitForMultipleObjects (stop event / connect) while idle. One request message in, one
## response message out, then the instance is recycled.
##
## Requests (one JSON object per message, "action" selects). All but ping need an `app_id`; after
## `register`, only the user who registered an app_id may use it.
##   register     app_id, work_dir, interval_minutes, [feeds_file], [max_age_days]
##                feeds_file is a one-time import, used only while the app has no subscriptions
##   unregister   drops the app and its subscriptions
##   subscribe    url, [name], [interval_minutes]          add one feed
##   unsubscribe  url                                      remove one feed
##   set_feeds    feeds:[{url,name,enabled,interval_minutes} | "url"]   make the list exactly this
##   list_feeds   the app's subscriptions with fetch status
##   ack          up_to_id   "I have taken every article up to this id"; once all subscribers of a
##                feed acked, the daemon deletes those articles
##   refresh      fetch the app's feeds now, ignoring backoff
##   status       the caller's apps; delivered_up_to / acked_up_to / unacked per app
##   ping
## Every response is {"ok": true, ...} or {"ok": false, "error": "..."}.
import std/[json, strutils, os, times, tables]
import winim/lean
import feedcore/[types, statestore]
import ./[common, registry, feedstore, feedlist]

proc ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl: LPCWSTR, revision: DWORD,
    sd: ptr PSECURITY_DESCRIPTOR, size: ptr ULONG): WINBOOL
  {.stdcall, dynlib: "advapi32.dll", importc.}

const SDDL_REVISION_1 = 1

const
  PoolSize = 3
  MaxRequestBytes = 256 * 1024
  IoTimeoutMs = 5000
  # SYSTEM + Administrators: full; any logged-on user: read/write (clients are ordinary desktop apps)
  PipeSddl = "D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;AU)"

var
  firstInstance: HANDLE = INVALID_HANDLE_VALUE
  threads: array[PoolSize, Thread[int]]

proc createInstance(first: bool): HANDLE =
  var sd: PSECURITY_DESCRIPTOR
  var sa = SECURITY_ATTRIBUTES(nLength: DWORD(sizeof(SECURITY_ATTRIBUTES)), bInheritHandle: FALSE)
  if ConvertStringSecurityDescriptorToSecurityDescriptorW(PipeSddl, SDDL_REVISION_1, addr sd, nil) != 0:
    sa.lpSecurityDescriptor = sd
  defer:
    if sd != nil: discard LocalFree(cast[HLOCAL](sd))
  var openMode = DWORD(PIPE_ACCESS_DUPLEX or FILE_FLAG_OVERLAPPED)
  if first: openMode = openMode or DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE)
  CreateNamedPipeW(pipeName(), openMode,
                   PIPE_TYPE_MESSAGE or PIPE_READMODE_MESSAGE or PIPE_WAIT or PIPE_REJECT_REMOTE_CLIENTS,
                   PIPE_UNLIMITED_INSTANCES, MaxRequestBytes, MaxRequestBytes, 0,
                   (if sa.lpSecurityDescriptor != nil: addr sa else: nil))

# -- Overlapped I/O with a timeout and a stop check -----------------------------

proc finishIo(pipe: HANDLE, ov: var OVERLAPPED, started: bool, timeoutMs: DWORD): int =
  ## Bytes transferred, or -1 on timeout / stop / error (the pending I/O is cancelled first).
  if not started and GetLastError() != ERROR_IO_PENDING: return -1
  let handles = [stopEvent, ov.hEvent]
  let rc = WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, timeoutMs)
  var n: DWORD
  if rc == WAIT_OBJECT_0 + 1:
    if GetOverlappedResult(pipe, addr ov, addr n, FALSE) != 0: return int(n)
    return -1
  discard CancelIoEx(pipe, addr ov)
  discard GetOverlappedResult(pipe, addr ov, addr n, TRUE)
  -1

proc readRequest(pipe: HANDLE, ev: HANDLE, buf: var string, err: var string): string =
  ## `buf` is the worker's own MaxRequestBytes buffer, reused for every request.
  var ov = OVERLAPPED(hEvent: ev)
  discard ResetEvent(ev)
  var got: DWORD
  let started = ReadFile(pipe, addr buf[0], DWORD(buf.len), addr got, addr ov) != 0
  let n = if started: int(got) else: finishIo(pipe, ov, false, IoTimeoutMs)
  if n < 0:
    err = "no request received"
    return ""
  buf[0 ..< n]

proc writeResponse(pipe: HANDLE, ev: HANDLE, msg: string) =
  var ov = OVERLAPPED(hEvent: ev)
  discard ResetEvent(ev)
  var put: DWORD
  let started = WriteFile(pipe, unsafeAddr msg[0], DWORD(msg.len), addr put, addr ov) != 0
  if not started: discard finishIo(pipe, ov, false, IoTimeoutMs)
  discard FlushFileBuffers(pipe)

# -- Request handling ---------------------------------------------------------------

proc fail(msg: string): JsonNode = %*{"ok": false, "error": msg}

proc validAppId(s: string): bool =
  if s.len < 1 or s.len > 32 or s[0] notin {'a'..'z'}: return false
  for c in s:
    if c notin {'a'..'z', '0'..'9', '_', '-'}: return false
  true

proc validLocalPath(p: string): bool =
  ## Absolute path on a local drive ("C:\..."); no UNC / device paths, no ".." steps.
  p.len >= 4 and p[0] in {'A'..'Z', 'a'..'z'} and p[1] == ':' and p[2] in {'\\', '/'} and
    not p.contains("..") and '\0' notin p

proc canWriteDir(dir: string): bool =
  ## Under the caller's impersonation: can it create a file in `dir`?
  let probe = dir / ".feeddaemon.probe"
  let h = CreateFileW(probe, GENERIC_WRITE, 0, nil, CREATE_ALWAYS,
                      FILE_ATTRIBUTE_NORMAL or FILE_FLAG_DELETE_ON_CLOSE, 0)
  if h == INVALID_HANDLE_VALUE: return false
  discard CloseHandle(h)
  true

proc callerSid(pipe: HANDLE): string =
  let token = captureClientToken(pipe)
  if token == 0: return ""
  result = tokenSidHex(token)
  discard CloseHandle(token)

proc doRegister(pipe: HANDLE, req: JsonNode, sid: string): JsonNode =
  let appId = req{"app_id"}.getStr()
  let workDir = req{"work_dir"}.getStr().replace('/', '\\')
  let feedsFile = req{"feeds_file"}.getStr().replace('/', '\\')
  let interval = req{"interval_minutes"}.getInt(15)
  if not validAppId(appId): return fail("app_id must be 1-32 chars of a-z, 0-9, _ or -, starting with a letter")
  if not validLocalPath(workDir): return fail("work_dir must be an absolute local path")
  if feedsFile.len > 0 and not validLocalPath(feedsFile): return fail("feeds_file must be an absolute local path")
  if interval < MinInterval or interval > MaxInterval:
    return fail("interval_minutes must be " & $MinInterval & ".." & $MaxInterval)
  if sid.len == 0: return fail("cannot identify the calling user")
  if ownerOf(appId, sid) == oSomeoneElse: return fail("app_id is registered by another user")
  let token = captureClientToken(pipe)
  if token == 0: return fail("cannot identify the calling user")
  # Everything below is checked as the client, never as the service account.
  var problem = ""
  var imported: seq[SubSpec]
  var maxAge = req{"max_age_days"}.getInt(0)
  if not impersonate(token): problem = "cannot impersonate the calling user"
  else:
    defer: revert()
    if not dirExists(workDir): problem = "work_dir does not exist"
    elif not canWriteDir(workDir): problem = "work_dir is not writable by the calling user"
    else:
      if maxAge < 1: maxAge = readMaxAgeDays(workDir)
      if feedsFile.len > 0 and storeSubCount(appId) == 0:
        try: imported = loadFeedList(feedsFile)
        except CatchableError as e: problem = "feeds_file unreadable: " & e.msg
  if problem.len > 0:
    discard CloseHandle(token)
    return fail(problem)
  let notifyName = register(appId, workDir, feedsFile, sid, interval, clamp(maxAge, 1, 365), token,
                            req{"notify"}.getBool())
  storeEnsureApp(appId)
  if imported.len > 0:
    discard storeSetSubs(appId, imported[0 ..< min(imported.len, MaxFeedsPerApp)], interval)
  logLine("registered " & appId & " (" & workDir & ", every " & $interval & " min, " & $storeSubCount(appId) & " feed(s))")
  let c = storeCursor(appId)
  result = %*{"ok": true, "app_id": appId, "interval_minutes": interval, "feeds": storeSubCount(appId),
              "delivered_up_to": c.delivered, "acked_up_to": c.acked}
  if notifyName.len > 0: result["notify_event"] = %notifyName

proc feedStatus(): Table[string, FeedState] =
  try: loadFeedStates(dataDir() / "feedstate.json")
  except CatchableError: initTable[string, FeedState]()

proc listFeeds(appId: string): JsonNode =
  let states = feedStatus()
  var arr = newJArray()
  for s in storeListSubs(appId):
    var n = %*{"url": s.url, "name": s.name, "interval_minutes": s.intervalMin, "articles": s.articles,
               "last_fetch": (if s.lastFetch > 0: fromUnix(s.lastFetch).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'") else: "")}
    if s.url in states:
      let st = states[s.url]
      n["http_status"] = %st.lastStatus
      n["consecutive_errors"] = %st.consecutiveErrorCount
      n["disabled"] = %st.disabled
    arr.add n
  %*{"ok": true, "feeds": arr}

proc kindOf(n: JsonNode): JsonNodeKind =
  ## req{"x"}.kind dereferences nil (SIGSEGV) when the key is absent; this answers JNull instead.
  if n == nil: JNull else: n.kind

proc doSetFeeds(appId: string, req: JsonNode, interval: int): JsonNode =
  if kindOf(req{"feeds"}) != JArray: return fail("feeds must be an array")
  var specs: seq[SubSpec]
  for f in req["feeds"]:
    var s: SubSpec
    if specFromJson(f, s): specs.add s
  if specs.len > MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app")
  let r = storeSetSubs(appId, specs, interval)
  scheduleDeliver(appId)
  %*{"ok": true, "added": r.added, "removed": r.removed, "feeds": specs.len}

proc dispatch(pipe: HANDLE, raw: string): JsonNode =
  var req: JsonNode
  try: req = parseJson(raw)
  except CatchableError: return fail("request is not valid JSON")
  if req.kind != JObject: return fail("request must be a JSON object")
  let action = req{"action"}.getStr()
  if action == "ping": return %*{"ok": true, "service": ServiceName}
  if action == "": return fail("missing action")
  let appId = req{"app_id"}.getStr()
  let sid = callerSid(pipe)
  if action == "register": return doRegister(pipe, req, sid)
  if action == "status": return %*{"ok": true, "apps": statusJson(appId, sid)}
  if action == "get_config":
    return %*{"ok": true, "retention_days": retentionDays(), "max_retention_days": MaxRetentionDays}
  if action == "set_config":
    let v = req{"retention_days"}
    if v == nil or v.kind != JInt or v.getInt() < 1 or v.getInt() > MaxRetentionDays:
      return fail("retention_days must be an integer between 1 and " & $MaxRetentionDays)
    try: setRetentionDays(v.getInt())
    except CatchableError as e: return fail("could not write config.json: " & e.msg)
    storePrune()
    return %*{"ok": true, "retention_days": retentionDays()}
  if appId.len == 0: return fail("app_id required")
  case ownerOf(appId, sid)
  of oUnknown: return fail("unknown app_id (register first)")
  of oSomeoneElse: return fail("app_id belongs to another user")
  of oYou: discard
  let (interval, _) = defaults(appId)
  case action
  of "unregister":
    if unregister(appId): %*{"ok": true} else: fail("unknown app_id")
  of "subscribe":
    var spec: SubSpec
    if not specFromJson(req, spec): return fail("url must be a valid http(s) URL")
    if storeSubCount(appId) >= MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app")
    let isNew = storeAddSub(appId, spec, interval)
    scheduleDeliver(appId)
    %*{"ok": true, "new": isNew}
  of "unsubscribe":
    let removed = storeRemoveSub(appId, req{"url"}.getStr())
    %*{"ok": true, "removed": removed}
  of "set_feeds": doSetFeeds(appId, req, interval)
  of "list_feeds": listFeeds(appId)
  of "ack":
    if kindOf(req{"up_to_id"}) != JInt: return fail("up_to_id must be an integer")
    let c = storeAck(appId, req["up_to_id"].getBiggestInt())
    storePruneAcked()
    %*{"ok": true, "acked_up_to": c.acked, "delivered_up_to": c.delivered}
  of "refresh":
    if requestRefresh(appId) > 0: %*{"ok": true} else: fail("no matching registered app")
  else: fail("unknown action")

# -- Pool ---------------------------------------------------------------------------

proc serveLoop(idx: int) =
  let ev = CreateEventW(nil, TRUE, FALSE, nil)
  defer: discard CloseHandle(ev)
  var reqBuf = newStringUninit(MaxRequestBytes) # never zeroed, so its untouched pages stay free
  var pipe = firstInstance # worker 0 starts on the instance created (and verified) synchronously
  if idx != 0 or pipe == INVALID_HANDLE_VALUE: pipe = createInstance(false)
  while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0:
    if pipe == INVALID_HANDLE_VALUE:
      logLine("CreateNamedPipe failed, error " & $GetLastError())
      if WaitForSingleObject(stopEvent, 2000) == WAIT_OBJECT_0: break
      pipe = createInstance(false)
      continue
    var ov = OVERLAPPED(hEvent: ev)
    discard ResetEvent(ev)
    var connected = ConnectNamedPipe(pipe, addr ov) != 0
    let err = GetLastError()
    if not connected:
      if err == ERROR_PIPE_CONNECTED: connected = true
      elif err == ERROR_IO_PENDING:
        let handles = [stopEvent, ev]
        if WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, INFINITE) == WAIT_OBJECT_0 + 1:
          connected = true
        else:
          discard CancelIoEx(pipe, addr ov)
    if connected:
      var e = ""
      let raw = readRequest(pipe, ev, reqBuf, e)
      var resp: JsonNode
      if raw.len == 0: resp = fail(e)
      else:
        try: resp = dispatch(pipe, raw)
        except CatchableError as ex:
          logLine("request failed: " & ex.msg)
          resp = fail("internal error")
      try: writeResponse(pipe, ev, $resp)
      except CatchableError: discard
    discard DisconnectNamedPipe(pipe)
    discard CloseHandle(pipe)
    pipe = INVALID_HANDLE_VALUE
    if WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0: pipe = createInstance(false)
  if pipe != INVALID_HANDLE_VALUE: discard CloseHandle(pipe)

proc workerMain(idx: int) {.thread.} =
  {.cast(gcsafe).}:
    serveLoop(idx)

proc startPipeServer*(): bool =
  ## False if the pipe name is already taken (another instance, or a squatter).
  firstInstance = createInstance(true)
  if firstInstance == INVALID_HANDLE_VALUE:
    logLine("cannot create " & pipeName() & ", error " & $GetLastError())
    return false
  for i in 0 ..< PoolSize: createThread(threads[i], workerMain, i)
  true

proc stopPipeServer*() =
  ## stopEvent must already be set; every worker is blocked on it or finishing a bounded request.
  joinThreads(threads)
