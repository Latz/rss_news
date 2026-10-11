## The request handler shared by the Unix socket and the HTTP server: one JSON object in, one out.
## Same actions and field names as the Windows daemon's pipe protocol, plus `articles` (pull by id).
## `appId` is already authenticated by the transport: for the Unix socket it is the request's own
## app_id (the socket is private to the user), for HTTP it comes from the bearer token.
import std/[json, tables, times, os]
import feedcore/[types, statestore]
import ./[common, registry, feedstore, feedlist]

const
  MaxArticlesPerCall = 1000
  DefaultArticlesPerCall = 200

proc fail*(msg: string): JsonNode = %*{"ok": false, "error": msg}

proc badFeedInterval(spec: SubSpec): string =
  ## "" if the per-feed interval is fine (0 = the app's default), else the error for the client.
  if spec.intervalMin != 0 and (spec.intervalMin < MinInterval or spec.intervalMin > MaxInterval):
    "interval_minutes of " & spec.url & " must be " & $MinInterval & ".." & $MaxInterval
  else: ""

proc kindOf*(n: JsonNode): JsonNodeKind =
  ## req{"x"}.kind raises a nil dereference for an absent key; this answers JNull instead.
  if n == nil: JNull else: n.kind

proc iso(t: int64): string =
  if t > 0: fromUnix(t).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'") else: ""

proc feedStatus(): Table[string, FeedState] =
  try: loadFeedStates(dataDir() / "feedstate.json")
  except CatchableError: initTable[string, FeedState]()

proc listFeeds(appId: string): JsonNode =
  let states = feedStatus()
  var arr = newJArray()
  for s in storeListSubs(appId):
    var n = %*{"url": s.url, "name": s.name, "interval_minutes": s.intervalMin, "articles": s.articles,
               "last_fetch": iso(s.lastFetch)}
    if s.url in states:
      let st = states[s.url]
      n["http_status"] = %st.lastStatus
      n["consecutive_errors"] = %st.consecutiveErrorCount
      n["disabled"] = %st.disabled
      n["next_check"] = %iso(st.nextEligibleCheck.toUnix)
      n["quiet_polls"] = %st.consecutiveNoChangeCount
    arr.add n
  %*{"ok": true, "feeds": arr}

proc statusJson(only: string): JsonNode =
  result = newJArray()
  for id in appIds():
    if only.len > 0 and id != only: continue
    let c = storeCursor(id)
    result.add %*{"app_id": id, "interval_minutes": appInterval(id), "feeds": storeSubCount(id),
                  "delivered_up_to": c.delivered, "acked_up_to": c.acked, "unacked": c.unacked}

proc articleJson(a: Article): JsonNode =
  %*{"id": a.id, "url": a.item.link, "feed_url": a.item.feedUrl, "feed_title": a.item.feedTitle,
     "title": a.item.title, "guid": a.item.guid, "summary": a.item.summary, "content": a.item.body,
     "image_url": a.item.imageUrl, "published_at": a.item.publishedTime.toUnix}

proc doArticles(appId: string, req: JsonNode): JsonNode =
  ## Pull: articles of the app's feeds after `after_id` (default: the app's acked cursor), oldest first.
  let limit = clamp(req{"limit"}.getInt(DefaultArticlesPerCall), 1, MaxArticlesPerCall)
  let after =
    if kindOf(req{"after_id"}) == JInt: req["after_id"].getBiggestInt()
    else: storeCursor(appId).acked
  let rows = storeArticles(appId, after, limit + 1)
  var arr = newJArray()
  for i in 0 ..< min(rows.len, limit): arr.add articleJson(rows[i])
  let last = if arr.len > 0: rows[arr.len - 1].id else: after
  if arr.len > 0:
    storeMarkDelivered(appId, last)
    logLine(appId & ": delivered " & $arr.len & " article(s) (id " & $rows[0].id & ".." & $last & ")")
  %*{"ok": true, "articles": arr, "last_id": last, "more": rows.len > limit}

proc handle*(req: JsonNode, appId: string, remote: bool): JsonNode =
  ## remote = the caller came over the network: it may only act as its own app and not change daemon config.
  if req.kind != JObject: return fail("request must be a JSON object")
  let action = req{"action"}.getStr()
  case action
  of "": return fail("missing action")
  of "ping": return %*{"ok": true, "service": ServiceName}
  of "get_config":
    return %*{"ok": true, "retention_days": retentionDays(), "max_retention_days": MaxRetentionDays}
  of "set_config":
    if remote: return fail("set_config is only available on the local socket")
    let v = req{"retention_days"}
    if v == nil or v.kind != JInt or v.getInt() < 0 or v.getInt() > MaxRetentionDays:
      return fail("retention_days must be an integer between 0 (keep forever) and " & $MaxRetentionDays)
    try: setRetentionDays(v.getInt())
    except CatchableError as e: return fail("could not write config.json: " & e.msg)
    storePrune()
    return %*{"ok": true, "retention_days": retentionDays()}
  of "create_token", "revoke_token":
    ## The local socket is the trust boundary (private to the user), so tokens can be managed from feeddaemonctl.
    if remote: return fail(action & " is only available on the local socket")
    let id = req{"app_id"}.getStr()
    if not validAppId(id): return fail("app_id must be 1-32 chars of a-z, 0-9, _ or -, starting with a letter")
    if action == "revoke_token":
      let n = revokeTokens(id)
      logLine("token revoked for " & id & " (" & $n & ")")
      return %*{"ok": true, "app_id": id, "revoked": n}
    let interval = req{"interval_minutes"}.getInt(DefaultInterval)
    if interval < MinInterval or interval > MaxInterval:
      return fail("interval_minutes must be " & $MinInterval & ".." & $MaxInterval)
    let tok = createToken(id, interval)
    logLine("token created for " & id & " (every " & $interval & " min)")
    return %*{"ok": true, "app_id": id, "token": tok}
  of "status": return %*{"ok": true, "apps": statusJson(if remote: appId else: req{"app_id"}.getStr())}
  else: discard
  if appId.len == 0: return fail("app_id required")
  if action == "register":
    if not validAppId(appId): return fail("app_id must be 1-32 chars of a-z, 0-9, _ or -, starting with a letter")
    let interval = req{"interval_minutes"}.getInt(DefaultInterval)
    if interval < MinInterval or interval > MaxInterval:
      return fail("interval_minutes must be " & $MinInterval & ".." & $MaxInterval)
    registerApp(appId, interval)
    storeEnsureApp(appId)
    if kindOf(req{"feeds"}) == JArray:
      var specs: seq[SubSpec]
      for f in req["feeds"]:
        var s: SubSpec
        if specFromJson(f, s):
          let bad = badFeedInterval(s)
          if bad.len > 0: return fail(bad)
          specs.add s
      if specs.len > MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app")
      discard storeSetSubs(appId, specs, interval)
      signalWake()
    logLine("registered " & appId & " (every " & $interval & " min, " & $storeSubCount(appId) & " feed(s))")
    let c = storeCursor(appId)
    return %*{"ok": true, "app_id": appId, "interval_minutes": interval, "feeds": storeSubCount(appId),
              "delivered_up_to": c.delivered, "acked_up_to": c.acked}
  let interval = appInterval(appId)
  if interval < 0: return fail("unknown app_id (register first)")
  case action
  of "unregister":
    storeRemoveApp(appId)
    if unregisterApp(appId):
      logLine("unregistered " & appId)
      %*{"ok": true}
    else: fail("unknown app_id")
  of "subscribe":
    var spec: SubSpec
    if not specFromJson(req, spec): return fail("url must be a valid http(s) URL")
    let bad = badFeedInterval(spec)
    if bad.len > 0: return fail(bad)
    if storeSubCount(appId) >= MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app")
    let isNew = storeAddSub(appId, spec, interval)
    logLine(appId & ": subscribe " & spec.url & (if isNew: " (new)" else: " (already subscribed)"))
    signalWake()
    %*{"ok": true, "new": isNew}
  of "unsubscribe":
    let removed = storeRemoveSub(appId, req{"url"}.getStr())
    logLine(appId & ": unsubscribe " & req{"url"}.getStr() & " (removed " & $removed & ")")
    %*{"ok": true, "removed": removed}
  of "set_feeds":
    if kindOf(req{"feeds"}) != JArray: return fail("feeds must be an array")
    var specs: seq[SubSpec]
    for f in req["feeds"]:
      var s: SubSpec
      if specFromJson(f, s):
        let bad = badFeedInterval(s)
        if bad.len > 0: return fail(bad)
        specs.add s
    if specs.len > MaxFeedsPerApp: return fail("at most " & $MaxFeedsPerApp & " feeds per app")
    let r = storeSetSubs(appId, specs, interval)
    logLine(appId & ": set_feeds +" & $r.added & " -" & $r.removed & ", now " & $specs.len)
    signalWake()
    %*{"ok": true, "added": r.added, "removed": r.removed, "feeds": specs.len}
  of "list_feeds": listFeeds(appId)
  of "articles": doArticles(appId, req)
  of "ack":
    if kindOf(req{"up_to_id"}) != JInt: return fail("up_to_id must be an integer")
    let c = storeAck(appId, req["up_to_id"].getBiggestInt())
    logLine(appId & ": ack up to " & $req["up_to_id"].getBiggestInt() & " (acked_up_to " & $c.acked & ")")
    %*{"ok": true, "acked_up_to": c.acked, "delivered_up_to": c.delivered}
  of "refresh":
    discard storeForce(appId)
    logLine(appId & ": refresh requested")
    signalWake()
    %*{"ok": true}
  else: fail("unknown action")
