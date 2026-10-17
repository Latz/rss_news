## OpenAlex (https://openalex.org) as a feed: an address `https://api.openalex.org/works?search=fuzzing` in the feed
## list is not RSS but a JSON API. This module is the pure part (no network): which addresses it is, the request with
## its defaults, and the answer turned into entries. `ingest.nim` fetches and stores.
##
## The API is free; without a key all requests from one network share a small daily budget, so ingest fetches each
## OpenAlex feed at most every few hours, and an optional key (`openAlexKey` in config.json) lifts the limit.
import std/[json, strutils, times, uri]

type OaEntry* = object
  guid*, title*, link*, pdfUrl*, body*, author*: string
  categories*: seq[string]
  published*: int64

const
  OaHost = "api.openalex.org"
  Select = "id,doi,title,publication_date,authorships,abstract_inverted_index,primary_location,open_access,primary_topic"
  MaxAuthors = 25

const
  MinEverySec* = 6 * 3600       ## with a key: every feed at most every 6 hours
  FreeRequestsPerDay = 40       ## without a key about 100 requests a day are shared by the network; this program uses at most 40

func everySec*(feeds: int, hasKey: bool): int =
  ## How long a feed rests between two requests: 6 hours, or longer when many feeds would use up the free daily budget
  ## (no key: all feeds together stay within `FreeRequestsPerDay` requests a day).
  if hasKey or feeds <= 0: MinEverySec
  else: max(MinEverySec, (feeds * 86400 + FreeRequestsPerDay - 1) div FreeRequestsPerDay)

func isOpenAlexUrl*(url: string): bool =
  ## An address of the works endpoint of the OpenAlex API.
  let u = parseUri(url)
  u.hostname.toLowerAscii == OaHost and u.path.startsWith("/works")

func queryKeys(query: string): seq[string] =
  for part in query.split('&'):
    let k = part.split('=')[0]
    if k.len > 0: result.add k.replace("_", "-").toLowerAscii

func requestUrl*(url: string, apiKey = "", perPage = 50): string =
  ## The address with what a feed needs added when the user did not give it: newest first, 50 results, only the fields
  ## that are read, the key. Everything the user wrote (search, filter, ...) stays as it is.
  let u = parseUri(url)
  let keys = queryKeys(u.query)
  result = url
  var sep = if u.query.len > 0: "&" else: "?"
  template add(k, v: string) =
    result.add sep & k & "=" & v
    sep = "&"
  if "sort" notin keys: add("sort", "publication_date:desc")
  if "per-page" notin keys: add("per-page", $perPage)
  if "select" notin keys: add("select", Select)
  if apiKey.len > 0 and "api-key" notin keys: add("api_key", apiKey)

func searchTerm*(url: string): string =
  ## The search words of the address ("" if it has none).
  for part in parseUri(url).query.split('&'):
    if part.startsWith("search="):
      return decodeUrl(part[7 .. ^1])
    if part.startsWith("filter=") and result.len == 0:
      result = decodeUrl(part[7 .. ^1])

func feedTitle*(url: string): string =
  let t = searchTerm(url)
  if t.len > 0: "OpenAlex: " & t else: "OpenAlex"

func abstractOf*(index: JsonNode): string =
  ## OpenAlex ships abstracts as an inverted index {"word": [positions]}; the text is rebuilt in position order.
  if index == nil or index.kind != JObject: return
  var words: seq[(int, string)]
  for word, positions in index:
    if positions.kind != JArray: continue
    for p in positions: words.add (p.getInt, word)
  if words.len == 0: return
  var ordered = newSeq[string](words.len)
  var top = 0
  for (pos, word) in words:
    if pos >= ordered.len: ordered.setLen(pos + 1)
    ordered[pos] = word
    top = max(top, pos)
  ordered.setLen(top + 1)
  result = ordered.join(" ").splitWhitespace.join(" ")

proc dateOf(s: string): int64 =
  try: parse(s, "yyyy-MM-dd", utc()).toTime.toUnix
  except CatchableError: 0

func str(n: JsonNode, key: string): string =
  if n != nil and n.kind == JObject: n{key}.getStr else: ""

proc doiOf(w: JsonNode): string =
  let d = w.str("doi")
  const prefix = "https://doi.org/"
  if d.startsWith(prefix): d[prefix.len .. ^1].toLowerAscii else: d.toLowerAscii

func looksLikePdf(url: string): bool =
  let low = url.toLowerAscii
  ".pdf" in low or "/pdf" in low

proc parseWorks*(body: string): seq[OaEntry] =
  ## Entries of an answer of the works endpoint; raises JsonParsingError on anything that is not JSON.
  let j = parseJson(body)
  let results = j{"results"}
  if results == nil or results.kind != JArray: raise newException(ValueError, "not an OpenAlex answer")
  for w in results:
    var title = w.str("title")
    if title.len == 0: title = w.str("display_name")
    if title.len == 0: continue
    let doi = doiOf(w)
    let loc = w{"primary_location"}
    var e = OaEntry(title: title, published: dateOf(w.str("publication_date")), body: abstractOf(w{"abstract_inverted_index"}))
    e.guid = if doi.len > 0: "https://doi.org/" & doi else: w.str("id")
    e.link = loc.str("landing_page_url")
    if e.link.len == 0: e.link = e.guid
    # an arXiv paper has a DataCite DOI "10.48550/arxiv.<id>": link it as arXiv so it merges with the arXiv feeds
    if doi.startsWith("10.48550/arxiv."): e.link = "https://arxiv.org/abs/" & doi[15 .. ^1]
    e.pdfUrl = loc.str("pdf_url")
    if not looksLikePdf(e.pdfUrl): e.pdfUrl = ""            # often just the DOI page again
    if e.pdfUrl.len == 0:
      let oa = w{"open_access"}.str("oa_url")
      if looksLikePdf(oa): e.pdfUrl = oa
    var names: seq[string]
    let auth = w{"authorships"}
    if auth != nil and auth.kind == JArray:
      for a in auth:
        let n = a{"author"}.str("display_name")
        if n.len > 0 and names.len < MaxAuthors: names.add n.replace(",", " ").replace(";", " ")
    e.author = names.join("; ")
    let field = w{"primary_topic"}{"field"}.str("display_name")
    if field.len > 0: e.categories.add field.replace(" ", "-")      # categories are space separated tokens
    result.add e
