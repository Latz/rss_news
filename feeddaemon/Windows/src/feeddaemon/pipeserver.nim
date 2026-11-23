## Named-pipe JSON-RPC server: a small pool of threads, each owning one pipe instance at a time and
## blocked in WaitForMultipleObjects (stop event / connect) while idle. One request message in, one
## response message out, then the instance is recycled.
##
## The protocol is feeddaemon/API.md (v1). Requests: one JSON object per message, "action" selects. All but ping
## need an `app_id`; after `register`, only the user who registered an app_id may use it.
##   register     app_id, [work_dir], [interval_minutes], [max_interval_minutes], [feeds], [feeds_file], [max_age_days], [notify]
##                feeds: the app's whole list (as set_feeds); feeds_file: see below
##                with work_dir the daemon copies the articles into <work_dir>\feeds.db (file sink); without it
##                the app pulls them with `articles` like on Linux
##                without interval_minutes the daemon decides: the app keeps its interval, a new app gets 15
##                feeds_file is a one-time import, used only while the app has no subscriptions
##   articles     [after_id] (default: acked cursor), [limit] 1..1000 (default 200): pull, oldest first
##   unregister   drops the app and its subscriptions
##   subscribe    url, [name], [interval_minutes], [max_interval_minutes]   add one feed
##   unsubscribe  url                                      remove one feed
##   set_feeds    feeds:[{url,name,enabled,interval_minutes,max_interval_minutes} | "url"]   make the list exactly this
##   list_feeds   the app's subscriptions with fetch status
##   check_feed   url (subscribed): a live diagnosis of the feed (feedcheck), blocks for up to 10 s
##   ack          up_to_id   "I have taken every article up to this id"; once all subscribers of a
##                feed acked, the daemon deletes those articles
##   refresh      fetch the app's feeds now, ignoring backoff
##   status       the caller's apps; delivered_up_to / acked_up_to / unacked per app
##   ping
## Every response is {"ok": true, ...} or {"ok": false, "error": "...", "code": "..."} (codes: API.md).
import std/[json, strutils, os, times, tables]
import winim/lean
import feedcore/[types, statestore, feedcheck]
import ./[common, registry, feedstore, feedlist, scheduler]

proc ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl: LPCWSTR, revision: DWORD,
    sd: ptr PSECURITY_DESCRIPTOR, size: ptr ULONG): WINBOOL
  {.stdcall, dynlib: "advapi32.dll", importc.}

const SDDL_REVISION_1 = 1

const
  PoolSize = 3
  MaxRequestBytes = 1024 * 1024   # set_feeds with 5000 feeds is ~600 KB
  IoTimeoutMs = 5000
  # a real client writes right after connecting; a silent one must not hold one of the PoolSize workers for long
  RequestTimeoutMs = 1000
  # SYSTEM + Administrators: full; any logged-on user: read/write (clients are ordinary desktop apps)
  PipeSddl = "D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;AU)"

var
  firstInstance: HANDLE = INVALID_HANDLE_VALUE
  threads: array[PoolSize, Thread[int]]

proc createInstance(first: bool): HANDLE =
  var securityDescriptor: PSECURITY_DESCRIPTOR
  var securityAttributes = SECURITY_ATTRIBUTES(nLength: DWORD(sizeof(SECURITY_ATTRIBUTES)), bInheritHandle: FALSE)
  if ConvertStringSecurityDescriptorToSecurityDescriptorW(PipeSddl, SDDL_REVISION_1, addr securityDescriptor, nil) != 0:
    securityAttributes.lpSecurityDescriptor = securityDescriptor
  defer:
    if securityDescriptor != nil: discard LocalFree(cast[HLOCAL](securityDescriptor))
  var openMode = DWORD(PIPE_ACCESS_DUPLEX or FILE_FLAG_OVERLAPPED)
  if first: openMode = openMode or DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE)
  CreateNamedPipeW(pipeName(), openMode,
                   PIPE_TYPE_MESSAGE or PIPE_READMODE_MESSAGE or PIPE_WAIT or PIPE_REJECT_REMOTE_CLIENTS,
                   PIPE_UNLIMITED_INSTANCES, MaxRequestBytes, MaxRequestBytes, 0,
                   (if securityAttributes.lpSecurityDescriptor != nil: addr securityAttributes else: nil))

# -- Overlapped I/O with a timeout and a stop check -----------------------------

proc finishIo(pipe: HANDLE, overlapped: var OVERLAPPED, started: bool, timeoutMs: DWORD): int =
  ## Bytes transferred, or -1 on timeout / stop / error (the pending I/O is cancelled first).
  if not started and GetLastError() != ERROR_IO_PENDING: return -1
  let handles = [stopEvent, overlapped.hEvent]
  let waitResult = WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, timeoutMs)
  var bytesTransferred: DWORD
  if waitResult == WAIT_OBJECT_0 + 1:
    if GetOverlappedResult(pipe, addr overlapped, addr bytesTransferred, FALSE) != 0: return int(bytesTransferred)
    return -1
  discard CancelIoEx(pipe, addr overlapped)
  discard GetOverlappedResult(pipe, addr overlapped, addr bytesTransferred, TRUE)
  -1

proc readRequest(pipe: HANDLE, completionEvent: HANDLE, requestBuffer: var string, errorMessage: var string): string =
  ## `buf` is the worker's own MaxRequestBytes buffer, reused for every request.
  var overlapped = OVERLAPPED(hEvent: completionEvent)
  discard ResetEvent(completionEvent)
  var bytesRead: DWORD
  let started = ReadFile(pipe, addr requestBuffer[0], DWORD(requestBuffer.len), addr bytesRead, addr overlapped) != 0
  let byteCount = if started: int(bytesRead) else: finishIo(pipe, overlapped, false, RequestTimeoutMs)
  if byteCount < 0:
    errorMessage = "no request received"
    return ""
  requestBuffer[0 ..< byteCount]

proc writeResponse(pipe: HANDLE, completionEvent: HANDLE, msg: string) =
  var overlapped = OVERLAPPED(hEvent: completionEvent)
  discard ResetEvent(completionEvent)
  var bytesWritten: DWORD
  let started = WriteFile(pipe, unsafeAddr msg[0], DWORD(msg.len), addr bytesWritten, addr overlapped) != 0
  if not started: discard finishIo(pipe, overlapped, false, IoTimeoutMs)
  discard FlushFileBuffers(pipe)

# -- Request handling ---------------------------------------------------------------

proc fail(msg: string, code = "bad_request"): JsonNode = %*{"ok": false, "error": msg, "code": code}

const
  KnownActions = ["", "ping", "register", "status", "get_config", "set_config", "unregister", "subscribe", "unsubscribe",
                  "set_feeds", "list_feeds", "check_feed", "articles", "ack", "log", "refresh"]
  Capabilities = ["articles", "ack", "check_feed", "log", "file_sink", "notify_event"]
  CheckTimeoutMs = 10_000
  MaxArticlesPerCall = 1000
  DefaultArticlesPerCall = 200

proc validAppId(appId: string): bool =
  if appId.len < 1 or appId.len > 32 or appId[0] notin {'a'..'z'}: return false
  for character in appId:
    if character notin {'a'..'z', '0'..'9', '_', '-'}: return false
  true

proc validLocalPath(path: string): bool =
  ## Absolute path on a local drive ("C:\..."); no UNC / device paths, no ".." steps.
  path.len >= 4 and path[0] in {'A'..'Z', 'a'..'z'} and path[1] == ':' and path[2] in {'\\', '/'} and
    not path.contains("..") and '\0' notin path

proc canWriteDir(dir: string): bool =
  ## Under the caller's impersonation: can it create a file in `dir`?
  let probe = dir / ".feeddaemon.probe"
  let probeHandle = CreateFileW(probe, GENERIC_WRITE, 0, nil, CREATE_ALWAYS,
                      FILE_ATTRIBUTE_NORMAL or FILE_FLAG_DELETE_ON_CLOSE, 0)
  if probeHandle == INVALID_HANDLE_VALUE: return false
  discard CloseHandle(probeHandle)
  true

proc callerSid(pipe: HANDLE): string =
  let token = captureClientToken(pipe)
  if token == 0: return ""
  result = tokenSidHex(token)
  discard CloseHandle(token)

proc callerIsAdmin(pipe: HANDLE): bool =
  let token = captureClientToken(pipe)
  if token == 0: return false
  result = tokenIsAdmin(token)
  discard CloseHandle(token)

proc kindOf(node: JsonNode): JsonNodeKind =
  ## req{"x"}.kind dereferences nil (SIGSEGV) when the key is absent; this answers JNull instead.
  if node == nil: JNull else: node.kind

proc doRegister(pipe: HANDLE, req: JsonNode, sid: string): JsonNode =
  let appId = req{"app_id"}.getStr()
  let workDir = req{"work_dir"}.getStr().replace('/', '\\')
  let feedsFile = req{"feeds_file"}.getStr().replace('/', '\\')
  # no interval from the client: the daemon decides (the one the app has, else 15)
  let interval = if req.hasKey("interval_minutes"): req["interval_minutes"].getInt(0)
                 elif defaults(appId).ok: defaults(appId).intervalMin
                 else: 15
  # same for the longest gap quiet-feed backoff may reach (0 = 1 day)
  let maxInterval = if req.hasKey("max_interval_minutes"): req["max_interval_minutes"].getInt(0)
                    elif defaults(appId).ok: defaults(appId).maxIntervalMin
                    else: 0
  if not validAppId(appId): return fail("app_id must be 1-32 chars of a-z, 0-9, _ or -, starting with a letter")
  if workDir.len > 0 and not validLocalPath(workDir): return fail("work_dir must be an absolute local path")
  if feedsFile.len > 0 and not validLocalPath(feedsFile): return fail("feeds_file must be an absolute local path")
  if interval < MinInterval or interval > MaxInterval:
    return fail("interval_minutes must be " & $MinInterval & ".." & $MaxInterval)
  if maxInterval < 0 or maxInterval > MaxMaxInterval:
    return fail("max_interval_minutes must be 0 (default, 1 day) or at most " & $MaxMaxInterval)
  var listed: seq[SubSpec]                      # `feeds`: the app's whole list, as with set_feeds (API.md)
  let hasFeeds = kindOf(req{"feeds"}) == JArray
  if hasFeeds:
    for feedJson in req["feeds"]:
      var spec: SubSpec
      if specFromJson(feedJson, spec): listed.add spec
    if listed.len > MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app", "limit_exceeded")
  if sid.len == 0: return fail("cannot identify the calling user", "forbidden")
  if ownerOf(appId, sid) == oSomeoneElse: return fail("app_id is registered by another user", "forbidden")
  let token = captureClientToken(pipe)
  if token == 0: return fail("cannot identify the calling user", "forbidden")
  # Everything below is checked as the client, never as the service account.
  var problem = ""
  var imported: seq[SubSpec]
  var maxAge = req{"max_age_days"}.getInt(0)
  if not impersonate(token): problem = "cannot impersonate the calling user"
  else:
    defer: revert()
    if workDir.len > 0 and not dirExists(workDir): problem = "work_dir does not exist"
    elif workDir.len > 0 and not canWriteDir(workDir): problem = "work_dir is not writable by the calling user"
    else:
      if maxAge < 1 and workDir.len > 0: maxAge = readMaxAgeDays(workDir)
      if maxAge < 1: maxAge = 14
      if feedsFile.len > 0 and storeSubCount(appId) == 0:
        try: imported = loadFeedList(feedsFile)
        except CatchableError as failure: problem = "feeds_file unreadable: " & failure.msg
  if problem.len > 0:
    discard CloseHandle(token)
    return fail(problem)
  let notifyName = register(appId, workDir, feedsFile, sid, interval, maxInterval, clamp(maxAge, 1, 365), token,
                            req{"notify"}.getBool())
  storeEnsureApp(appId)
  if hasFeeds:
    discard storeSetSubs(appId, listed, interval, maxInterval)
    scheduleDeliver(appId)
  elif imported.len > 0:
    discard storeSetSubs(appId, imported[0 ..< min(imported.len, MaxFeedsPerApp)], interval, maxInterval)
  logLine("registered " & appId & " (" & workDir & ", every " & $interval & " min, " & $storeSubCount(appId) & " feed(s))")
  let cursor = storeCursor(appId)
  result = %*{"ok": true, "app_id": appId, "interval_minutes": interval, "max_interval_minutes": maxInterval, "feeds": storeSubCount(appId),
              "delivered_up_to": cursor.delivered, "acked_up_to": cursor.acked}
  if notifyName.len > 0: result["notify_event"] = %notifyName

proc feedStatus(): Table[string, FeedState] =
  try: loadFeedStates(dataDir() / "feedstate.json")
  except CatchableError: initTable[string, FeedState]()

proc listFeeds(appId: string): JsonNode =
  let states = feedStatus()
  var feedsJson = newJArray()
  for subscription in storeListSubs(appId):
    var feedJson = %*{"url": subscription.url, "name": subscription.name, "interval_minutes": subscription.intervalMin, "max_interval_minutes": subscription.maxIntervalMin, "articles": subscription.articles,
                       "last_fetch": (if subscription.lastFetch > 0: fromUnix(subscription.lastFetch).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'") else: "")}
    if subscription.url in states:
      let feedState = states[subscription.url]
      feedJson["http_status"] = %feedState.lastStatus
      feedJson["consecutive_errors"] = %feedState.consecutiveErrorCount
      feedJson["disabled"] = %feedState.disabled
      let intervalSec = (feedState.nextEligibleCheck - feedState.lastCheckedAt).inSeconds   # the current gap, backoff included
      if feedState.lastCheckedAt.toUnix > 0 and intervalSec > 0: feedJson["check_interval_seconds"] = %intervalSec
      feedJson["next_check"] = %(if feedState.nextEligibleCheck.toUnix > 0: feedState.nextEligibleCheck.utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'") else: "")
      feedJson["quiet_polls"] = %feedState.consecutiveNoChangeCount
    feedsJson.add feedJson
  %*{"ok": true, "feeds": feedsJson}

proc doSetFeeds(appId: string, req: JsonNode, interval, maxInterval: int): JsonNode =
  if kindOf(req{"feeds"}) != JArray: return fail("feeds must be an array")
  var specs: seq[SubSpec]
  for feedJson in req["feeds"]:
    var spec: SubSpec
    if specFromJson(feedJson, spec): specs.add spec
  if specs.len > MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app", "limit_exceeded")
  let changes = storeSetSubs(appId, specs, interval, maxInterval)
  scheduleDeliver(appId)
  %*{"ok": true, "added": changes.added, "removed": changes.removed, "feeds": specs.len}

proc doArticles(appId: string, req: JsonNode): JsonNode =
  ## Pull: articles of the app's feeds after `after_id` (default: the acked cursor), oldest first. For a pull app
  ## (no work_dir) this moves `delivered` like on Linux; for a file-sink app the sink owns that cursor.
  let limit = clamp(req{"limit"}.getInt(DefaultArticlesPerCall), 1, MaxArticlesPerCall)
  let afterId = if kindOf(req{"after_id"}) == JInt: req["after_id"].getBiggestInt() else: storeCursor(appId).acked
  let rows = storeArticles(appId, afterId, limit + 1)
  var articlesJson = newJArray()
  for i in 0 ..< min(rows.len, limit): articlesJson.add articleJson(rows[i])
  let lastId = if articlesJson.len > 0: rows[articlesJson.len - 1].id else: afterId
  if articlesJson.len > 0 and not hasFileSink(appId): storeMarkDelivered(appId, lastId)
  %*{"ok": true, "articles": articlesJson, "last_id": lastId, "more": rows.len > limit}

proc dispatch(pipe: HANDLE, raw: string): JsonNode =
  var req: JsonNode
  try: req = parseJson(raw)
  except CatchableError: return fail("request is not valid JSON")
  if req.kind != JObject: return fail("request must be a JSON object")
  let action = req{"action"}.getStr()
  if action notin KnownActions: return fail("unknown action", "unknown_action")
  if action == "ping":
    return %*{"ok": true, "service": ServiceName, "api": ApiVersion, "version": DaemonVersion, "platform": "windows",
              "capabilities": Capabilities}
  if action == "": return fail("missing action")
  let appId = req{"app_id"}.getStr()
  let sid = callerSid(pipe)
  if action == "register": return doRegister(pipe, req, sid)
  if action == "status": return %*{"ok": true, "apps": statusJson(appId, sid)}
  if action == "get_config":
    return %*{"ok": true, "retention_days": retentionDays(), "max_retention_days": MaxRetentionDays}
  if action == "set_config":
    # retention is global and prunes every user's unacked articles, so it is not any registered user's to change
    if not callerIsAdmin(pipe): return fail("set_config needs an elevated administrator", "forbidden")
    let retentionJson = req{"retention_days"}
    if retentionJson == nil or retentionJson.kind != JInt or retentionJson.getInt() < 0 or retentionJson.getInt() > MaxRetentionDays:
      return fail("retention_days must be an integer between 0 (keep forever) and " & $MaxRetentionDays)
    try: setRetentionDays(retentionJson.getInt())
    except CatchableError as failure: return fail("could not write config.json: " & failure.msg, "internal")
    storePrune(seenKeepSec())
    return %*{"ok": true, "retention_days": retentionDays()}
  if appId.len == 0: return fail("app_id required")
  case ownerOf(appId, sid)
  of oUnknown: return fail("unknown app_id (register first)", "not_found")
  of oSomeoneElse: return fail("app_id belongs to another user", "forbidden")
  of oYou: discard
  let (interval, maxInterval, _) = defaults(appId)
  case action
  of "unregister":
    if unregister(appId): %*{"ok": true} else: fail("unknown app_id", "not_found")
  of "subscribe":
    var spec: SubSpec
    if not specFromJson(req, spec): return fail("url must be a valid http(s) URL")
    if storeSubCount(appId) >= MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app", "limit_exceeded")
    let isNew = storeAddSub(appId, spec, interval, maxInterval)
    scheduleDeliver(appId)
    %*{"ok": true, "new": isNew}
  of "unsubscribe":
    let removed = storeRemoveSub(appId, req{"url"}.getStr())
    %*{"ok": true, "removed": removed}
  of "set_feeds": doSetFeeds(appId, req, interval, maxInterval)
  of "list_feeds": listFeeds(appId)
  of "check_feed":   # holds this pipe worker for up to CheckTimeoutMs; only a subscribed feed, so no arbitrary fetches
    let url = req{"url"}.getStr()
    var subscribed = false
    for subscription in storeListSubs(appId):
      if subscription.url == url: subscribed = true
    if not subscribed: return fail("not a subscribed feed", "not_found")
    %*{"ok": true, "report": checkReport(url, CheckTimeoutMs, userAgent())}
  of "articles": doArticles(appId, req)
  of "ack":
    if kindOf(req{"up_to_id"}) != JInt: return fail("up_to_id must be an integer")
    let cursor = storeAck(appId, req["up_to_id"].getBiggestInt())
    %*{"ok": true, "acked_up_to": cursor.acked, "delivered_up_to": cursor.delivered}
  of "log":
    let tail = logTail(req{"since"}.getBiggestInt(0))
    %*{"ok": true, "lines": tail.lines, "last": tail.last}
  of "refresh":
    if requestRefresh(appId) > 0: %*{"ok": true} else: fail("no matching registered app", "not_found")
  else: fail("unknown action", "unknown_action")

# -- Pool ---------------------------------------------------------------------------

proc serveLoop(workerIndex: int) =
  let ioEvent = CreateEventW(nil, TRUE, FALSE, nil)
  defer: discard CloseHandle(ioEvent)
  var reqBuf = newStringUninit(MaxRequestBytes) # never zeroed, so its untouched pages stay free
  var pipe = firstInstance # worker 0 starts on the instance created (and verified) synchronously
  if workerIndex != 0 or pipe == INVALID_HANDLE_VALUE: pipe = createInstance(false)
  while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0:
    if pipe == INVALID_HANDLE_VALUE:
      logLine("CreateNamedPipe failed, error " & $GetLastError())
      if WaitForSingleObject(stopEvent, 2000) == WAIT_OBJECT_0: break
      pipe = createInstance(false)
      continue
    var overlapped = OVERLAPPED(hEvent: ioEvent)
    discard ResetEvent(ioEvent)
    var connected = ConnectNamedPipe(pipe, addr overlapped) != 0
    let connectError = GetLastError()
    if not connected:
      if connectError == ERROR_PIPE_CONNECTED: connected = true
      elif connectError == ERROR_IO_PENDING:
        let handles = [stopEvent, ioEvent]
        if WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, INFINITE) == WAIT_OBJECT_0 + 1:
          connected = true
        else:
          discard CancelIoEx(pipe, addr overlapped)
    if connected:
      var errorMessage = ""
      let raw = readRequest(pipe, ioEvent, reqBuf, errorMessage)
      var response: JsonNode
      # A failed read (timeout, or a message over MaxRequestBytes) gets no reply: the client may still be writing,
      # and FlushFileBuffers would then wait for it forever.
      if errorMessage.len > 0: discard
      elif raw.len == 0: response = fail("empty request")
      else:
        try: response = dispatch(pipe, raw)
        except CatchableError as failure:
          logLine("request failed: " & failure.msg)
          response = fail("internal error", "internal")
      if response != nil:
        try: writeResponse(pipe, ioEvent, $response)
        except CatchableError: discard
    discard DisconnectNamedPipe(pipe)
    discard CloseHandle(pipe)
    pipe = INVALID_HANDLE_VALUE
    if WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0: pipe = createInstance(false)
  if pipe != INVALID_HANDLE_VALUE: discard CloseHandle(pipe)

proc workerMain(workerIndex: int) {.thread.} =
  {.cast(gcsafe).}:
    serveLoop(workerIndex)

proc startPipeServer*(): bool =
  ## False if the pipe name is already taken (another instance, or a squatter).
  firstInstance = createInstance(true)
  if firstInstance == INVALID_HANDLE_VALUE:
    logLine("cannot create " & pipeName() & ", error " & $GetLastError())
    return false
  for workerIndex in 0 ..< PoolSize: createThread(threads[workerIndex], workerMain, workerIndex)
  true

proc stopPipeServer*() =
  ## stopEvent must already be set; every worker is blocked on it or finishing a bounded request.
  joinThreads(threads)
