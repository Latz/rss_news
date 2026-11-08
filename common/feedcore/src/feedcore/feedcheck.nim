## A detailed one-off check of a feed address (reachability, HTTP status, validity, newest/oldest item) as JSON,
## plus its text form. The daemon runs it for feeddaemonctl ("check_feed"); feeddaemonctl runs it itself for a local daemon.
import std/[json, tables, times, strutils]
import ./[http, feedbody, charset, types]

proc checkReport*(url: string, timeoutMs: int, userAgent: string): JsonNode =
  ## Never raises; safe on a worker thread. `reached` = an HTTP answer came back; `error` = transport failure text.
  result = %*{"url": url, "reached": false}
  var session: HttpSession
  try:
    session = openSession(userAgent)
    let started = epochTime()
    let response = httpGet(session, url, timeoutMs)
    result["reached"] = %true
    result["ms"] = %int((epochTime() - started) * 1000)
    result["status"] = %response.statusCode
    result["content_type"] = %response.headers.getOrDefault("content-type", "")
    result["size"] = %response.body.len
    result["permanent_url"] = %response.permanentUrl
    if response.statusCode == 200:
      let prefix = response.body[0 ..< min(1024, response.body.len)]
      let parsed = parseFeedBody(transcodeToUtf8(response.body, detectCharset(response.headers.getOrDefault("content-type", ""), prefix)), 100_000, 0)
      result["feed_ok"] = %parsed.ok
      result["feed_error"] = %parsed.error
      result["items"] = %parsed.items.len
      var oldest, newest: FeedItem
      for item in parsed.items:   # items without a parseable date (epoch 0) are skipped
        if item.publishedTime.toUnix <= 0: continue
        if oldest.publishedTime.toUnix <= 0 or item.publishedTime < oldest.publishedTime: oldest = item
        if item.publishedTime > newest.publishedTime: newest = item
      if newest.publishedTime.toUnix > 0:
        result["newest"] = %*{"time": newest.publishedTime.toUnix, "title": newest.title}
        result["oldest"] = %*{"time": oldest.publishedTime.toUnix, "title": oldest.title}
  except CatchableError as err:
    result["error"] = %err.msg.splitLines()[0]
  finally:
    if session != nil: closeSession(session)

proc formatReport*(report: JsonNode, checkedBy: string): string =
  ## Lines separated by CRLF (for a Windows edit control).
  var lines = @["Address:      " & report{"url"}.getStr()]
  if not report{"reached"}.getBool():
    lines.add "Result:       NOT reachable: " & report{"error"}.getStr("unknown error")
  else:
    let status = report{"status"}.getInt()
    lines.add(if status != 200: "Result:       reachable, but HTTP " & $status
              elif report{"feed_ok"}.getBool(): "Result:       OK, valid feed with " & $report{"items"}.getInt() & " items"
              else: "Result:       reachable, but not a valid feed: " & report{"feed_error"}.getStr())
    lines.add "Time:         " & $report{"ms"}.getInt() & " ms"
    lines.add "HTTP status:  " & $status
    lines.add "Content-Type: " & report{"content_type"}.getStr("-")
    lines.add "Size:         " & $report{"size"}.getInt() & " bytes"
    if report{"permanent_url"}.getStr().len > 0: lines.add "Moved to:     " & report{"permanent_url"}.getStr() & "  (permanent redirect)"
    for (label, key) in [("Newest item:  ", "newest"), ("Oldest item:  ", "oldest")]:
      if report.hasKey(key):
        lines.add label & fromUnix(report[key]{"time"}.getBiggestInt()).local.format("yyyy-MM-dd HH:mm") & "  " & report[key]{"title"}.getStr()
  lines.add ""
  lines.add "(" & checkedBy & ")"
  lines.join("\r\n")
