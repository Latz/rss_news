## Where a site's feeds may be: the URLs worth probing, found without any network access.
## Ported from feed-seeker (TypeScript): metaLinks.ts, anchors/, blindsearch/urlGeneration.ts, challengeDetection.ts,
## checkFeed/oembed.ts. Deep search (crawling the site) is left out.
import std/[strutils, uri, tables, sets, sequtils]
from feedcore/htmlsanitize import attrValue, findLower, findChar, continuesWithLower
import ./endpoints

type
  SeekMode* = enum smFast, smStandard, smFull   ## which blind-search path lists are tried
  Candidate* = object
    url*: string
    linkTitle*: string   ## the <link title> or the anchor text, "" if none

const
  MaxUrlLength* = 2083            ## longer URLs are not generated (feed-seeker's limit)
  MaxGeneratedUrls* = 10_000
  MaxAnchorCandidates* = 50       ## a home page has hundreds of links; only feed-like ones are probed
  FeedHosts = ["feedburner.com", "feeds.feedburner.com", "feedproxy.google.com", "feeds2.feedburner.com"]
  MetaTypes = ["application/feed+json", "application/rss+xml", "application/atom+xml", "application/xml",
               "application/rdf+xml"]
  FeedPathHints = ["/rss", "/feed", "/atom", ".rss", ".atom", ".xml", ".json"]
  AnchorHints = ["rss", "feed", "atom", ".xml", ".json", "syndication"]

proc normalizeSite*(input: string): string =
  ## "example.com" -> "https://example.com"; a bare root loses its trailing "/".
  result = input.strip()
  if result.len == 0: return
  if "://" notin result:
    let colon = result.find(':')
    let hostPart = result.split('/')[0]
    if colon > 0 and colon < hostPart.len and not hostPart[colon + 1 .. ^1].allCharsInSet(Digits):
      return   # another scheme (mailto:, javascript:): left as it is, so it is not taken for a host
    result = "https://" & result
  let parsed = parseUri(result)
  if parsed.path in ["", "/"] and parsed.query.len == 0 and parsed.anchor.len == 0:
    result = parsed.scheme & "://" & parsed.hostname & (if parsed.port.len > 0: ":" & parsed.port else: "")

proc isHttpUrl*(url: string): bool =
  let lower = url.toLowerAscii()
  lower.startsWith("http://") or lower.startsWith("https://")

proc resolve*(href, base: string): string =
  ## Absolute http(s) URL of `href` on the page `base`, "" for other schemes (mailto:, javascript:, ...).
  let cleaned = href.strip()
  if cleaned.len == 0 or cleaned.startsWith("#"): return ""
  if cleaned.startsWith("//"): return resolve(parseUri(base).scheme & ":" & cleaned, base)
  if ':' in cleaned.split('/')[0] and not isHttpUrl(cleaned): return ""   # a scheme other than http(s)
  result = try: $combine(parseUri(base), parseUri(cleaned)) except CatchableError: ""
  if not isHttpUrl(result): result = ""
  let hashPos = result.find('#')
  if hashPos >= 0: result.setLen(hashPos)

proc hostOf*(url: string): string = (try: parseUri(url).hostname.toLowerAscii() except CatchableError: "")

proc isAllowedHost*(url, site: string): bool =
  ## Same host as the site, or a feed hosting service (FeedBurner).
  let host = hostOf(url)
  if host.len == 0: return false
  if host == hostOf(site): return true
  for feedHost in FeedHosts:
    if host == feedHost or host.endsWith("." & feedHost): return true

proc isOEmbed*(url: string): bool =
  ## WordPress oEmbed endpoints answer JSON that is not a feed.
  "/wp-json/oembed/" in url or "/oembed" in url

proc isChallenge*(headers: Table[string, string], body: string): bool =
  ## A bot-mitigation page (Cloudflare, AWS WAF, Vercel): no amount of retrying gets through.
  if headers.getOrDefault("cf-mitigated", "").toLowerAscii() == "challenge": return true
  if headers.getOrDefault("x-amzn-waf-action", "").toLowerAscii() == "captcha": return true
  let head = body[0 ..< min(body.len, 64 * 1024)]
  head.findLower("id=\"challenge-error-text\"") >= 0 or head.findLower("id='challenge-error-text'") >= 0 or
    head.findLower("vercel security checkpoint") >= 0

proc feedKind*(body: string): string =
  ## "json", "atom" or "rss" by the document's start; "" when it looks like none of them.
  var pos = 0
  if body.startsWith("\xEF\xBB\xBF"): pos = 3
  while pos < body.len and body[pos] in Whitespace: inc pos
  if pos < body.len and body[pos] == '{': return "json"
  let head = body[0 ..< min(body.len, 16 * 1024)]
  let feedPos = head.findLower("<feed")
  let rssPos = head.findLower("<rss")
  let rdfPos = head.findLower("<rdf:rdf")
  if feedPos >= 0 and (rssPos < 0 or feedPos < rssPos) and (rdfPos < 0 or feedPos < rdfPos): "atom"
  elif rssPos >= 0 or rdfPos >= 0: "rss"
  else: ""

proc tagText(html: string, openEnd: int, closeTag: string): string =
  ## The text between a tag ending at `openEnd` and its `closeTag`, tags removed, whitespace collapsed.
  let closePos = html.findLower(closeTag, openEnd + 1)
  if closePos < 0 or closePos - openEnd > 2000: return ""
  var inner = ""
  var inTag = false
  for ch in html[openEnd + 1 ..< closePos]:
    if ch == '<': inTag = true
    elif ch == '>': inTag = false
    elif not inTag: inner.add ch
  inner.splitWhitespace().join(" ")

proc tierOf(tag, url: string): int =
  ## The tier of a <link> element (see metaCandidates), -1 if it names no feed.
  let typeAttr = attrValue(tag, "type").toLowerAscii()
  if typeAttr in MetaTypes: return 0
  if "alternate" notin attrValue(tag, "rel").toLowerAscii(): return -1
  if ["rss", "xml", "atom", "json"].anyIt(it in typeAttr): 1
  elif FeedPathHints.anyIt(it in url.toLowerAscii()): 2
  else: -1

proc metaCandidates*(html, base: string): seq[Candidate] =
  ## <link> elements in three tiers (as feed-seeker's metaLinks): a feed MIME type; rel="alternate" with a
  ## type naming rss/xml/atom/json; rel="alternate" whose href looks like a feed path.
  var tiers: array[3, seq[Candidate]]
  var tagPos = html.findLower("<link")
  while tagPos >= 0:
    let tagEnd = html.findChar('>', tagPos)
    if tagEnd < 0: break
    let tag = html[tagPos .. tagEnd]
    let url = resolve(attrValue(tag, "href"), base)
    if url.len > 0:
      let tier = tierOf(tag, url)
      if tier >= 0: tiers[tier].add Candidate(url: url, linkTitle: attrValue(tag, "title").splitWhitespace().join(" "))
    tagPos = html.findLower("<link", tagEnd)
  var seen = initHashSet[string]()
  for tier in tiers:
    for candidate in tier:
      if not seen.containsOrIncl(candidate.url): result.add candidate

proc textUrls(html: string): seq[string] =
  ## http(s) URLs written as plain text in the page, trailing punctuation removed.
  var pos = html.findLower("http")
  while pos >= 0:
    if html.continuesWithLower("http://", pos) or html.continuesWithLower("https://", pos):
      var stop = pos
      while stop < html.len and html[stop] notin Whitespace + {'"', '\'', '<', '>', ')'}: inc stop
      var url = html[pos ..< stop]
      while url.len > 0 and url[^1] in {'.', ',', ';', ':', '!', '?'}: url.setLen(url.len - 1)
      result.add url
      pos = html.findLower("http", stop)
    else:
      pos = html.findLower("http", pos + 4)

proc anchorCandidates*(html, base: string): seq[Candidate] =
  ## <a href> and plain-text URLs on the site's own host (or FeedBurner) whose URL or link text looks like a feed.
  ## feed-seeker probes every same-host link; that is hundreds of requests on a home page, so only feed-like ones here.
  var seen = initHashSet[string]()
  template consider(candidateUrl, candidateText: string) =
    let url = candidateUrl
    let text = candidateText
    if result.len < MaxAnchorCandidates and url.len > 0 and url notin seen and isAllowedHost(url, base) and
       not isOEmbed(url) and (AnchorHints.anyIt(it in url.toLowerAscii()) or
                              text.toLowerAscii() in ["rss", "atom", "feed", "rss feed", "atom feed", "rss-feed"]):
      seen.incl url
      result.add Candidate(url: url, linkTitle: text)
  var tagPos = html.findLower("<a")
  while tagPos >= 0:
    let tagEnd = html.findChar('>', tagPos)
    if tagEnd < 0: break
    if tagPos + 2 < html.len and html[tagPos + 2] in Whitespace:
      let tag = html[tagPos .. tagEnd]
      consider(resolve(attrValue(tag, "href"), base), tagText(html, tagEnd, "</a"))
    tagPos = html.findLower("<a", tagEnd)
  for url in textUrls(html): consider(resolve(url, base), "")

proc endpointsFor*(mode: SeekMode): seq[string] =
  result = @Essential
  if mode >= smStandard: result.add @Standard
  if mode >= smFull: result.add @Comprehensive

proc addEndpoints(urls: var seq[string], basePath: string, endpoints: openArray[string]) =
  for endpoint in endpoints:
    if urls.len >= MaxGeneratedUrls: return
    let url = basePath & "/" & endpoint
    if url.len <= MaxUrlLength: urls.add url

proc blindCandidates*(site: string, mode: SeekMode): seq[string] =
  ## Every path level of `site`, from the page itself up to the origin, joined with every endpoint
  ## (feed-seeker's generateEndpointUrls; the query of `site` is dropped).
  if not isHttpUrl(site) or site.len > MaxUrlLength: return
  let parsed = parseUri(site)
  let origin = parsed.scheme & "://" & parsed.hostname & (if parsed.port.len > 0: ":" & parsed.port else: "")
  var path = origin & parsed.path
  while path.len > origin.len and path.endsWith("/"): path.setLen(path.len - 1)
  let endpoints = endpointsFor(mode)
  while path.len >= origin.len:
    result.addEndpoints(path, endpoints)
    if result.len >= MaxGeneratedUrls: return
    let slash = path.rfind('/')
    if slash < 0 or slash < origin.len: break
    path = path[0 ..< slash]
