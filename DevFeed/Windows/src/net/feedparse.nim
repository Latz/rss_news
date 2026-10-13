## Feed adapter: feedcore (common/feedcore) fetches and parses RSS 2.0 / RSS 1.0 / Atom / JSON Feed; this module maps
## its items to DevFeed's ParsedFeed (Markdown body from the item's raw HTML, teaser, item type).
import std/[strutils, times]
import feedcore/[parser, types as fc]
import markdown, ../model/types
export markdown

type
  ParsedItem* = object
    guid*, title*, link*, author*, content*, teaser*, category*: string
    published*: int64
    itemType*: FeedItemType

  ParsedFeed* = object
    title*, kind*: string
    items*: seq[ParsedItem]

proc toParsed*(items: seq[fc.FeedItem], isAtom = false): ParsedFeed =
  ## feedcore items (parsed with keepHtml = true) -> DevFeed items.
  result.kind = if isAtom: "atom" else: "rss"
  if items.len > 0: result.title = items[0].feedTitle
  for it in items:
    var p: ParsedItem
    p.title = it.title.replace('\n', ' ')
    p.link = it.link
    p.guid = if it.guid.len > 0: it.guid elif it.link.len > 0: it.link else: it.title
    p.author = it.author
    p.published = max(0'i64, it.publishedTime.toUnix)
    p.category = if it.categories.len > 0: it.categories[0] else: ""
    let raw = if it.html.len > 0: it.html elif it.body.len > 0: it.body else: it.summary
    p.content = if raw.strip.len == 0: "" elif '<' in raw: htmlToMarkdown(raw) else: raw.strip
    if p.title.len == 0: p.title = p.link
    if p.title.len == 0: continue
    p.teaser = teaserOf(p.content)
    p.itemType = detectType(p.title, p.link)
    result.items.add p

proc parseFeed*(body: string, contentType = "", feedUrl = ""): ParsedFeed =
  ## Raises ValueError when `body` is no feed.
  let r = parser.parseFeed(body, contentType, feedUrl = feedUrl, keepHtml = true)
  if not r.ok: raise newException(ValueError, r.error)
  let head = body[0 ..< min(body.len, 2000)].toLowerAscii
  toParsed(r.items, "<feed" in head and "<rss" notin head)
