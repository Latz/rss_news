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
  for item in items:
    var parsedItem: ParsedItem
    parsedItem.title = item.title.replace('\n', ' ')
    parsedItem.link = item.link
    parsedItem.guid = if item.guid.len > 0: item.guid elif item.link.len > 0: item.link else: item.title
    parsedItem.author = item.author
    parsedItem.published = max(0'i64, item.publishedTime.toUnix)
    parsedItem.category = if item.categories.len > 0: item.categories[0] else: ""
    let raw = if item.html.len > 0: item.html elif item.body.len > 0: item.body else: item.summary
    parsedItem.content = if raw.strip.len == 0: "" elif '<' in raw: htmlToMarkdown(raw) else: raw.strip
    if parsedItem.title.len == 0: parsedItem.title = parsedItem.link
    if parsedItem.title.len == 0: continue
    parsedItem.teaser = teaserOf(parsedItem.content)
    parsedItem.itemType = detectType(parsedItem.title, parsedItem.link)
    result.items.add parsedItem

proc parseFeed*(body: string, contentType = "", feedUrl = ""): ParsedFeed =
  ## Raises ValueError when `body` is no feed.
  let parsed = parser.parseFeed(body, contentType, feedUrl = feedUrl, keepHtml = true)
  if not parsed.ok: raise newException(ValueError, parsed.error)
  let head = body[0 ..< min(body.len, 2000)].toLowerAscii
  toParsed(parsed.items, "<feed" in head and "<rss" notin head)
