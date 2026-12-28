## One candidate URL: fetched and checked with feedcore's parser (RSS 2.0/1.0, Atom, JSON Feed).
import std/[strutils, tables]
import feedcore/[http, charset, feedbody]
from feedcore/htmlsanitize import findLower, findChar
import ./candidates

type ProbeResult* = object
  isFeed*: bool
  kind*: string           ## "rss", "atom" or "json"
  title*: string          ## the feed's own title, "" if it has none
  challenged*: bool       ## blocked by a bot-mitigation page
  permanentUrl*: string   ## where a chain of permanent redirects ended, "" if none
  status*: int            ## HTTP status, 0 when the request failed
  body*: string           ## the decoded page (only kept when asked for: the site's own page)
  error*: string

proc jsonTitleOf(body: string): string =
  let pos = body.find("\"title\"")
  if pos >= 0:
    let open = body.find('"', body.find(':', pos) + 1)
    let close = body.find('"', open + 1)
    if open > 0 and close > open: result = body[open + 1 ..< close].strip()

proc feedTitleOf(body, kind: string): string =
  ## The channel/feed title from the head of the document, for feeds without items.
  if kind == "json": return jsonTitleOf(body)
  let start = body.findLower("<title")
  if start < 0: return ""
  let openEnd = body.findChar('>', start)
  let close = body.findLower("</title", openEnd)
  if openEnd < 0 or close < 0: return ""
  var title = body[openEnd + 1 ..< close]
  if title.startsWith("<![CDATA[") and title.endsWith("]]>"): title = title[9 ..< ^3]
  title.splitWhitespace().join(" ")

proc takeFeed(result: var ProbeResult, body: string) =
  ## A page that was fetched fine: a feed, or why not.
  let parsed = parseFeedBody(body, 1, 0)
  if not parsed.ok: result.error = parsed.error
  else:
    result.isFeed = true
    result.kind = feedKind(body)
    if result.kind.len == 0: result.kind = "rss"
    result.title = if parsed.items.len > 0 and parsed.items[0].feedTitle.len > 0: parsed.items[0].feedTitle
                   else: feedTitleOf(body, result.kind)

proc probe*(session: HttpSession, url: string, timeoutMs: int, keepBody = false): ProbeResult =
  ## Never raises: a transport failure comes back as `error`.
  if isOEmbed(url):
    result.error = "oEmbed endpoint"
  else:
    try:
      let response = httpGet(session, url, timeoutMs)
      result.status = response.statusCode
      result.permanentUrl = response.permanentUrl
      let prefix = response.body[0 ..< min(1024, response.body.len)]
      let body = transcodeToUtf8(response.body, detectCharset(response.headers.getOrDefault("content-type", ""), prefix))
      if keepBody: result.body = body
      if isChallenge(response.headers, body): result.challenged = true
      elif response.statusCode != 200: result.error = "HTTP " & $response.statusCode
      else: result.takeFeed(body)
    except CatchableError as err:
      result.error = err.msg.splitLines()[0]
