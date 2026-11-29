## The request handler shared by the Unix socket and the HTTP server: one JSON object in, one out.
## Same actions and field names as the Windows daemon's pipe protocol, plus `articles` (pull by id).
## `appId` is already authenticated by the transport: for the Unix socket it is the request's own
## app_id (the socket is private to the user), for HTTP it comes from the bearer token.
import std/[json, tables, times, os]
import feedcore/[types, statestore, feedcheck]
import ./[common, registry, feedstore, feedlist, pairing]

const
  MaxArticlesPerCall = 1000
  DefaultArticlesPerCall = 200

proc fail*(errorMessage: string, code = "bad_request"): JsonNode =
  ## `code` is the stable, machine-readable part (see API.md); `error` is text for humans.
  %*{"ok": false, "error": errorMessage, "code": code}

const KnownActions = ["", "ping", "get_config", "set_config", "create_token", "revoke_token", "pair_list", "pair_answer", "status",
                      "register", "unregister", "subscribe", "unsubscribe", "set_feeds", "list_feeds", "check_feed", "articles", "ack", "log", "refresh"]
const Capabilities = ["articles", "ack", "watch", "events", "check_feed", "pairing", "log"]

proc badFeedInterval(spec: SubSpec): string =
  ## "" if the per-feed interval is fine (0 = the app's default), else the error for the client.
  if spec.intervalMin != 0 and (spec.intervalMin < MinInterval or spec.intervalMin > MaxInterval):
    "interval_minutes of " & spec.url & " must be " & $MinInterval & ".." & $MaxInterval
  elif spec.maxIntervalMin < 0 or spec.maxIntervalMin > MaxMaxInterval:
    "max_interval_minutes of " & spec.url & " must be 0 or at most " & $MaxMaxInterval
  else: ""

proc kindOf*(node: JsonNode): JsonNodeKind =
  ## req{"x"}.kind raises a nil dereference for an absent key; this answers JNull instead.
  if node == nil: JNull else: node.kind

proc iso(unixSeconds: int64): string =
  if unixSeconds > 0: fromUnix(unixSeconds).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'") else: ""

proc feedStatus(): Table[string, FeedState] =
  try: loadFeedStates(dataDir() / "feedstate.json")
  except CatchableError: initTable[string, FeedState]()

proc listFeeds(appId: string): JsonNode =
  let feedStates = feedStatus()
  var feedsJson = newJArray()
  for sub in storeListSubs(appId):
    var feedJson = %*{"url": sub.url, "name": sub.name, "interval_minutes": sub.intervalMin, "max_interval_minutes": sub.maxIntervalMin, "articles": sub.articles,
               "last_fetch": iso(sub.lastFetch)}
    if sub.url in feedStates:
      let feedState = feedStates[sub.url]
      feedJson["http_status"] = %feedState.lastStatus
      feedJson["consecutive_errors"] = %feedState.consecutiveErrorCount
      feedJson["disabled"] = %feedState.disabled
      let intervalSec = (feedState.nextEligibleCheck - feedState.lastCheckedAt).inSeconds   # the current gap, backoff included
      if feedState.lastCheckedAt.toUnix > 0 and intervalSec > 0: feedJson["check_interval_seconds"] = %intervalSec
      feedJson["next_check"] = %iso(feedState.nextEligibleCheck.toUnix)
      feedJson["quiet_polls"] = %feedState.consecutiveNoChangeCount
    feedsJson.add feedJson
  %*{"ok": true, "feeds": feedsJson}

proc statusJson(only: string): JsonNode =
  result = newJArray()
  for registeredAppId in appIds():
    if only.len > 0 and registeredAppId != only: continue
    let cursor = storeCursor(registeredAppId)
    let lastRun = storeAppRun(registeredAppId)
    result.add %*{"app_id": registeredAppId, "authorized": true,
                  "last_run": (if lastRun.at > 0: fromUnix(lastRun.at).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'") else: ""),
                  "last_status": lastRun.status, "last_new": lastRun.fresh, "interval_minutes": appInterval(registeredAppId), "feeds": storeSubCount(registeredAppId),
                  "delivered_up_to": cursor.delivered, "acked_up_to": cursor.acked, "unacked": cursor.unacked}

proc doArticles(appId: string, request: JsonNode): JsonNode =
  ## Pull: articles of the app's feeds after `after_id` (default: the app's acked cursor), oldest first.
  let limit = clamp(request{"limit"}.getInt(DefaultArticlesPerCall), 1, MaxArticlesPerCall)
  let afterId =
    if kindOf(request{"after_id"}) == JInt: request["after_id"].getBiggestInt()
    else: storeCursor(appId).acked
  let rows = storeArticles(appId, afterId, limit + 1)
  var articlesJson = newJArray()
  for i in 0 ..< min(rows.len, limit): articlesJson.add articleJson(rows[i])
  let lastId = if articlesJson.len > 0: rows[articlesJson.len - 1].id else: afterId
  if articlesJson.len > 0:
    storeMarkDelivered(appId, lastId)
    logLine(appId & ": delivered " & $articlesJson.len & " article(s) (id " & $rows[0].id & ".." & $lastId & ")")
  %*{"ok": true, "articles": articlesJson, "last_id": lastId, "more": rows.len > limit}

const PairActions* = ["pair_request", "pair_poll"]  ## the only actions HTTP answers without a token

proc handlePair*(request: JsonNode, clientIp: string): JsonNode =
  ## A client without a token asks for one (pair_request) and collects it once allowed (pair_poll).
  case request{"action"}.getStr()
  of "pair_request":
    let appId = request{"app_id"}.getStr()
    if not validTokenTarget(appId): return fail("app_id must be 1-32 chars of a-z, 0-9, _ or -, starting with a letter (or \"*\")")
    let pending = pairRequest(appId, request{"client_name"}.getStr(), clientIp)
    logLine("pairing request " & pending.code & ": " & appId & " from " & clientIp &
            (if pending.clientName.len > 0: " (" & pending.clientName & ")" else: ""), lvWarn)
    return %*{"ok": true, "request_id": pending.id, "code": pending.code, "expires_in": PairTtlS}
  of "pair_poll":
    let (state, token) = pairPoll(request{"request_id"}.getStr())
    if state == "unknown": return fail("unknown or expired pairing request", "not_found")
    result = %*{"ok": true, "state": state}
    if token.len > 0: result["token"] = %token
  else: return fail("not a pairing action")

const CheckTimeoutMs* = 10_000

proc checkFeedUrl*(request: JsonNode, appId: string, remote: bool): tuple[url, error: string] =
  ## The address a check_feed request may fetch: only one the app (a monitor token: the request's app_id) is subscribed to,
  ## so a token cannot make the daemon fetch arbitrary addresses.
  let app = if remote and appId == MonitorAppId: request{"app_id"}.getStr() else: appId
  let url = request{"url"}.getStr()
  for sub in storeListSubs(app):
    if sub.url == url: return (url, "")
  ("", "not a subscribed feed")  # callers answer it with code not_found

proc parseSpecs(feeds: JsonNode, specs: var seq[SubSpec]): JsonNode =
  ## the valid entries of a feeds array; nil, or the error reply when one has a bad interval or there are too many
  for feedEntry in feeds:
    var spec: SubSpec
    if specFromJson(feedEntry, spec):
      let intervalError = badFeedInterval(spec)
      if intervalError.len > 0: return fail(intervalError)
      specs.add spec
  if specs.len > MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app", "limit_exceeded")
  nil

proc handleAdmin(request: JsonNode, action, appId: string, remote: bool): JsonNode =
  ## the actions that need no registered app (config, tokens, pairing, status); nil = not one of them
  case action
  of "": return fail("missing action")
  of "ping": return %*{"ok": true, "service": ServiceName, "api": ApiVersion, "version": DaemonVersion,
                        "platform": "linux", "capabilities": Capabilities}
  of "get_config":
    return %*{"ok": true, "retention_days": retentionDays(), "max_retention_days": MaxRetentionDays}
  of "set_config":
    if remote: return fail("set_config is only available on the local socket", "forbidden")
    let retentionValue = request{"retention_days"}
    if retentionValue == nil or retentionValue.kind != JInt or retentionValue.getInt() < 0 or retentionValue.getInt() > MaxRetentionDays:
      return fail("retention_days must be an integer between 0 (keep forever) and " & $MaxRetentionDays)
    try: setRetentionDays(retentionValue.getInt())
    except CatchableError as error: return fail("could not write config.json: " & error.msg, "internal")
    storePrune()
    return %*{"ok": true, "retention_days": retentionDays()}
  of "create_token", "revoke_token":
    ## The local socket is the trust boundary (private to the user), so tokens can be managed from feeddaemonctl.
    if remote: return fail(action & " is only available on the local socket", "forbidden")
    let targetAppId = request{"app_id"}.getStr()
    if not validTokenTarget(targetAppId):
      return fail("app_id must be 1-32 chars of a-z, 0-9, _ or -, starting with a letter (or \"*\" for a monitor token)")
    if action == "revoke_token":
      let revokedCount = revokeTokens(targetAppId)
      logLine("token revoked for " & targetAppId & " (" & $revokedCount & ")")
      return %*{"ok": true, "app_id": targetAppId, "revoked": revokedCount}
    let intervalMinutes = request{"interval_minutes"}.getInt(DefaultInterval)
    if intervalMinutes < MinInterval or intervalMinutes > MaxInterval:
      return fail("interval_minutes must be " & $MinInterval & ".." & $MaxInterval)
    let token = createToken(targetAppId, intervalMinutes)
    logLine("token created for " & targetAppId & " (every " & $intervalMinutes & " min)")
    return %*{"ok": true, "app_id": targetAppId, "token": token}
  of "pair_list", "pair_answer":
    ## Allowing a pairing request creates a token, so like create_token it is local only.
    if remote: return fail(action & " is only available on the local socket", "forbidden")
    if action == "pair_list": return %*{"ok": true, "requests": pairList()}
    let intervalMinutes = request{"interval_minutes"}.getInt(DefaultInterval)
    if intervalMinutes < MinInterval or intervalMinutes > MaxInterval:
      return fail("interval_minutes must be " & $MinInterval & ".." & $MaxInterval)
    let approve = request{"approve"}.getBool()
    try:
      let answered = pairAnswer(request{"code"}.getStr(), approve, intervalMinutes)
      logLine("pairing " & answered.code & " " & (if approve: "allowed" else: "denied") & ": " & answered.appId & " from " & answered.ip)
      return %*{"ok": true, "app_id": answered.appId}
    except ValueError as error: return fail(error.msg)
  of "status": return %*{"ok": true, "apps": statusJson(if remote: appId else: request{"app_id"}.getStr())}
  else: discard
  nil

proc handleRegister(request: JsonNode, appId: string): JsonNode =
  if not validAppId(appId): return fail("app_id must be 1-32 chars of a-z, 0-9, _ or -, starting with a letter")
  # no interval from the client: the daemon decides (the one the app has, else the default)
  let intervalMinutes = if request.hasKey("interval_minutes"): request["interval_minutes"].getInt(0)
                        elif appInterval(appId) > 0: appInterval(appId)
                        else: DefaultInterval
  if intervalMinutes < MinInterval or intervalMinutes > MaxInterval:
    return fail("interval_minutes must be " & $MinInterval & ".." & $MaxInterval)
  let maxIntervalMinutes = if request.hasKey("max_interval_minutes"): request["max_interval_minutes"].getInt(0)
                           else: appMaxInterval(appId)
  if maxIntervalMinutes < 0 or maxIntervalMinutes > MaxMaxInterval:
    return fail("max_interval_minutes must be 0 (default, 1 day) or at most " & $MaxMaxInterval)
  registerApp(appId, intervalMinutes, maxIntervalMinutes)
  storeEnsureApp(appId)
  if kindOf(request{"feeds"}) == JArray:
    var specs: seq[SubSpec]
    let specError = parseSpecs(request["feeds"], specs)
    if specError != nil: return specError
    discard storeSetSubs(appId, specs, intervalMinutes, maxIntervalMinutes)
    signalWake()
    bumpData()   # the store may already hold articles of these feeds: tell the push streams
  logLine("registered " & appId & " (every " & $intervalMinutes & " min, " & $storeSubCount(appId) & " feed(s))")
  let cursor = storeCursor(appId)
  return %*{"ok": true, "app_id": appId, "interval_minutes": intervalMinutes, "max_interval_minutes": maxIntervalMinutes, "feeds": storeSubCount(appId),
            "delivered_up_to": cursor.delivered, "acked_up_to": cursor.acked}

proc handleAppAction(request: JsonNode, action, appId: string, remote: bool): JsonNode =
  ## the actions of a registered app
  let intervalMinutes = appInterval(appId)
  if intervalMinutes < 0: return fail("unknown app_id (register first)", "not_found")
  let maxIntervalMinutes = appMaxInterval(appId)
  case action
  of "unregister":
    storeRemoveApp(appId)
    if unregisterApp(appId):
      logLine("unregistered " & appId)
      %*{"ok": true}
    else: fail("unknown app_id", "not_found")
  of "subscribe":
    var spec: SubSpec
    if not specFromJson(request, spec): return fail("url must be a valid http(s) URL")
    let intervalError = badFeedInterval(spec)
    if intervalError.len > 0: return fail(intervalError)
    if storeSubCount(appId) >= MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app", "limit_exceeded")
    let isNew = storeAddSub(appId, spec, intervalMinutes, maxIntervalMinutes)
    logLine(appId & ": subscribe " & spec.url & (if isNew: " (new)" else: " (already subscribed)"))
    signalWake()
    bumpData()     # the feed may already have articles in the store (another app subscribes to it)
    %*{"ok": true, "new": isNew}
  of "unsubscribe":
    let removed = storeRemoveSub(appId, request{"url"}.getStr())
    logLine(appId & ": unsubscribe " & request{"url"}.getStr() & " (removed " & $removed & ")")
    %*{"ok": true, "removed": removed}
  of "set_feeds":
    if kindOf(request{"feeds"}) != JArray: return fail("feeds must be an array")
    var specs: seq[SubSpec]
    let specError = parseSpecs(request["feeds"], specs)
    if specError != nil: return specError
    let changes = storeSetSubs(appId, specs, intervalMinutes, maxIntervalMinutes)
    logLine(appId & ": set_feeds +" & $changes.added & " -" & $changes.removed & ", now " & $specs.len)
    signalWake()
    if changes.added > 0: bumpData()   # added feeds may already have articles in the store
    %*{"ok": true, "added": changes.added, "removed": changes.removed, "feeds": specs.len}
  of "list_feeds": listFeeds(appId)
  of "check_feed":   # blocks for up to CheckTimeoutMs: the HTTP server runs checkReport on a thread instead (see server.nim)
    let target = checkFeedUrl(request, appId, remote)
    if target.error.len > 0: return fail(target.error, "not_found")
    %*{"ok": true, "report": checkReport(target.url, CheckTimeoutMs, UserAgent)}
  of "articles": doArticles(appId, request)
  of "ack":
    if kindOf(request{"up_to_id"}) != JInt: return fail("up_to_id must be an integer")
    let cursor = storeAck(appId, request["up_to_id"].getBiggestInt())
    logLine(appId & ": ack up to " & $request["up_to_id"].getBiggestInt() & " (acked_up_to " & $cursor.acked & ")")
    %*{"ok": true, "acked_up_to": cursor.acked, "delivered_up_to": cursor.delivered}
  of "log":
    let tail = logTail(request{"since"}.getBiggestInt(0))
    %*{"ok": true, "lines": tail.lines, "last": tail.last}
  of "refresh":
    discard storeForce(appId)
    logLine(appId & ": refresh requested")
    signalWake()
    %*{"ok": true}
  else: fail("unknown action", "unknown_action")

proc handle*(request: JsonNode, appId: string, remote: bool): JsonNode =
  ## remote = the caller came over the network: it may only act as its own app and not change daemon config.
  if request.kind != JObject: return fail("request must be a JSON object")
  let action = request{"action"}.getStr()
  var appId = appId
  if remote and appId == MonitorAppId:  # monitor token: picks the app per request, read + refresh only
    if action notin ["ping", "get_config", "status", "list_feeds", "refresh", "check_feed"]:
      return fail(action & " is not allowed with a monitor token", "forbidden")
    if action == "status": return %*{"ok": true, "apps": statusJson(request{"app_id"}.getStr())}
    appId = request{"app_id"}.getStr()
  if action notin KnownActions: return fail("unknown action", "unknown_action")
  let admin = handleAdmin(request, action, appId, remote)
  if admin != nil: return admin
  if appId.len == 0: return fail("app_id required")
  if action == "register": return handleRegister(request, appId)
  handleAppAction(request, action, appId, remote)
