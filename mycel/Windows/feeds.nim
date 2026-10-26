## Feed-Abruf und -Parsing: duenner Adapter auf `feedcore` (gemeinsames Paket unter
## common/feedcore). feedcore liefert Charset-Erkennung, XML-Reparatur, RSS 2.0/1.0/Atom,
## Datumsformate und den WinHTTP-Transport (System-Zertifikate und Proxy, gzip/br).
## Hier werden nur die Felder auf Myzels schlanken `FeedItem` abgebildet.
import std/[strutils, tables, times]
import feedcore/[parser, types, http]

type
  FeedError* = object of CatchableError

  FeedItem* = object
    guid*, title*, link*, summary*: string
    published*: int64            ## Unix-Zeit, 0 = unbekannt

  ParsedFeed* = object
    title*: string
    items*: seq[FeedItem]

const UserAgent = "MyzelReader/0.1"

proc toItem*(item: types.FeedItem): FeedItem =
  ## feedcore-Eintrag -> Myzel-Eintrag. Die GUID faellt auf Link, dann Titel zurueck
  ## (derselbe Schluessel wie bei Daemon-Zeilen, siehe `daemonfeed.nim`).
  result = FeedItem(title: item.title, link: item.link, guid: item.guid,
    summary: if item.summary.len > 0: item.summary else: item.body,
    published: if item.publishedTime.toUnix > 0: item.publishedTime.toUnix else: 0)
  if result.guid.len == 0: result.guid = result.link
  if result.guid.len == 0: result.guid = result.title

proc toParsed*(items: seq[types.FeedItem]): ParsedFeed =
  ## feedcore-Eintraege (z. B. aus `FeedResult.items` des Fetchers) -> Myzels Feed; Eintraege ohne Titel entfallen.
  if items.len > 0: result.title = items[0].feedTitle
  for item in items:
    if item.title.len > 0: result.items.add toItem(item)

proc parseFeed*(raw: string, contentType = "", feedUrl = ""): ParsedFeed =
  ## Parst RSS/Atom; wirft `FeedError`, wenn der Inhalt kein Feed ist.
  let parsed = parser.parseFeed(raw, contentType, feedUrl = feedUrl)
  if not parsed.ok:
    raise newException(FeedError, if parsed.error.len > 0: parsed.error else: "Kein gueltiger Feed")
  toParsed(parsed.items)

proc fetchFeed*(url: string, timeoutMs = 15_000): ParsedFeed =
  ## Laedt und parst `url`; wirft `FeedError` bei Netz-, HTTP- oder Formatfehlern.
  var session: HttpSession
  try:
    session = openSession(UserAgent, "")
    let resp = httpGet(session, url, timeoutMs)
    if resp.statusCode != 200:
      raise newException(FeedError, "HTTP " & $resp.statusCode)
    result = parseFeed(resp.body, resp.headers.getOrDefault("content-type", ""), url)
  except FeedError:
    raise
  except CatchableError as e:
    raise newException(FeedError, e.msg.splitLines()[0])
  finally:
    if session != nil: closeSession(session)
