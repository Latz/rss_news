## OPML 2.0 import/export for the feed list -- the standard format other RSS
## readers use to exchange feed lists. Flat only: feeds have no folder/category
## concept (see config.nim's FeedConfig), so export writes one top-level
## <outline> per feed and import reads every <outline xmlUrl="..."> anywhere
## in the file, discarding any folder nesting other readers used.
import std/[xmltree, xmlparser, streams, strutils]
import ./config
import ./config/atomicwrite

proc feedsToOpml*(feeds: seq[FeedConfig]): string =
  ## Builds the OPML document: <opml><head><title/></head><body> with one flat
  ## <outline> per feed (text/title = display name, xmlUrl = feed URL).
  var body = newElement("body")
  for feed in feeds:
    let label = displayName(feed)
    var outline = newElement("outline")
    outline.attrs = {"text": label, "title": label, "type": "rss", "xmlUrl": feed.url}.toXmlAttributes
    body.add(outline)
  # header and root element around the outlines
  var head = newElement("head")
  var headTitle = newElement("title")
  headTitle.add(newText("InfoDrift Feeds"))
  head.add(headTitle)
  var opml = newElement("opml")
  opml.attrs = {"version": "2.0"}.toXmlAttributes
  opml.add(head)
  opml.add(body)
  # $ on an XmlNode doesn't emit the XML declaration, so prepend it
  "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" & $opml

proc parseOpml*(xmlText: string): seq[FeedConfig] =
  ## Recursively finds every <outline> with an xmlUrl (a feed; outlines
  ## without one are folders and are skipped, flattening any nesting).
  let root = parseXML(newStringStream(xmlText))   # raises on malformed XML
  for outline in root.findAll("outline"):
    let url = normalizeFeedUrl(outline.attr("xmlUrl"))
    if not isFeedUrl(url): continue
    # display label: prefer `text`, fall back to `title` (readers differ in which they set)
    let label = block:
      let text = outline.attr("text")
      if text.len > 0: text else: outline.attr("title")
    result.add(newFeed(url, label))

proc isOpmlFile*(path: string): bool =
  ## True when `path` is a readable XML document whose root is <opml> -- the
  ## check before importing, same pattern as config.isConfigFile.
  try:
    let root = parseXML(newStringStream(readFile(path)))
    root.tag.toLowerAscii() == "opml"
  except CatchableError:
    false

proc loadOpmlFile*(path: string): seq[FeedConfig] =
  ## Never raises: an unreadable/malformed file just yields no feeds.
  try:
    parseOpml(readFile(path))
  except CatchableError:
    @[]

proc saveOpmlFile*(feeds: seq[FeedConfig], path: string) =
  ## Exports the feed list to `path` (written atomically).
  writeFileAtomic(path, feedsToOpml(feeds))
