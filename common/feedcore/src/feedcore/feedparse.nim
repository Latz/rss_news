## Minimal RSS 2.0 / Atom item parsing, working directly off an XmlNode tree
## the caller has already parsed and validated (see fetcher.nim's
## parseFeedBody). Deliberately in-repo instead of using feednim's
## parseRSS/parseAtom: feednim's <summary>/<description> extraction
## (innerText) silently drops CDATA-wrapped text (Nim's xmltree.innerText
## only handles xnText/xnEntity/xnElement, not xnCData), which left
## FeedItem.summary empty -- and therefore the ticker's hover tooltip
## empty -- for any feed that CDATA-wraps its summary (e.g. heise's Atom
## feed). feednim's own CDATA handling elsewhere also does an unchecked
## content[0..8] slice that raises an uncatchable IndexDefect on text under
## 9 characters. textOf below fixes both by extracting text structurally
## (by XmlNode kind) instead of by slicing/prefix-sniffing the rendered string.
import std/[xmltree, strutils]
import ./types
import ./htmlsanitize

proc textOf*(node: XmlNode): string =
  ## Concatenates the text content of a node's children, recursing into
  ## child elements. Unlike stdlib innerText, this also includes xnCData
  ## children -- the actual fix, see module comment above.
  if node == nil:
    return ""
  result = ""
  for child in node.items:
    case child.kind
    of xnText, xnEntity, xnCData:
      result.add(child.text)
    of xnElement:
      result.add(child.textOf)
    else:
      discard

type ItemFields = object
  ## The first direct child element of an item/entry for each tag the extraction reads (nil if
  ## absent), found in one pass: `child` is a scan that copies a ref (reference counting) per child,
  ## and about fifteen lookups per item made that the main cost.
  title, link, description, contentEncoded, content, summary, pubDate, dcDate, guid, id: XmlNode
  published, updated, issued, modified, created: XmlNode
  georssPoint, geoLat, geoLong, geoLon: XmlNode
  dcCreator, author, itunesAuthor: XmlNode

proc fieldsOf(item: XmlNode): ItemFields =
  for child in item.items:
    if child.kind != xnElement: continue
    template first(field: untyped) =
      if result.field == nil: result.field = child
    case child.tag
    of "title": first(title)
    of "link": first(link)
    of "description": first(description)
    of "content:encoded": first(contentEncoded)
    of "content": first(content)
    of "summary": first(summary)
    of "pubDate": first(pubDate)
    of "dc:date": first(dcDate)
    of "guid": first(guid)
    of "id": first(id)
    of "published": first(published)
    of "updated": first(updated)
    of "issued": first(issued)
    of "modified": first(modified)
    of "created": first(created)
    of "georss:point": first(georssPoint)
    of "geo:lat": first(geoLat)
    of "geo:long": first(geoLong)
    of "geo:lon": first(geoLon)
    of "dc:creator": first(dcCreator)
    of "author": first(author)
    of "itunes:author": first(itunesAuthor)
    else: discard

proc isImageType(mime: string): bool = mime.toLowerAscii().startsWith("image/")

proc hasImageExtension(url: string): bool =
  let path = url.toLowerAscii().split('?')[0]
  path.endsWith(".jpg") or path.endsWith(".jpeg") or path.endsWith(".png") or path.endsWith(".gif")

type ImageSource = enum isEnclosure, isEnclosureLink, isMediaContent, isMediaThumbnail

proc collectImages(node: XmlNode, found: var array[ImageSource, string]) =
  ## The first usable URL of each kind among all descendants of `node`, in document order (as
  ## findAll per kind would find them, in one walk).
  for child in node.items:
    if child.kind != xnElement: continue
    case child.tag
    of "enclosure":
      if found[isEnclosure].len == 0 and isImageType(child.attr("type")):
        found[isEnclosure] = cleanImageUrl(child.attr("url"))
    of "link":
      if found[isEnclosureLink].len == 0 and child.attr("rel") == "enclosure" and isImageType(child.attr("type")):
        found[isEnclosureLink] = cleanImageUrl(child.attr("href"))
    of "media:content":
      if found[isMediaContent].len == 0:
        let url = cleanImageUrl(child.attr("url"))
        if url.len > 0 and child.attr("medium") != "video" and
           (child.attr("medium") == "image" or isImageType(child.attr("type")) or hasImageExtension(url)):
          found[isMediaContent] = url
    of "media:thumbnail":
      if found[isMediaThumbnail].len == 0:
        found[isMediaThumbnail] = cleanImageUrl(child.attr("url"))
    else: discard
    if found[isEnclosure].len > 0: return  # the first kind wins anyway
    collectImages(child, found)

proc imageUrlOf(node: XmlNode, htmlCandidates: openArray[string]): string =
  ## The article's lead image: an image <enclosure> / Atom enclosure link, media:content,
  ## media:thumbnail, else the first <img> of the item's HTML (content, then description).
  var found: array[ImageSource, string]
  collectImages(node, found)
  for url in found:
    if url.len > 0: return url
  for html in htmlCandidates:
    let url = cleanImageUrl(firstImageSrc(html))
    if url.len > 0: return url
  ""

proc fullContentOf(text: string): string =
  ## Plain text of an item's full content (the element's text), cut to MaxBodyBytes on a UTF-8 boundary.
  if text.len == 0: return ""
  sanitizeToPlainText(text, MaxBodyBytes)

proc authorOf(fields: ItemFields): string =
  ## RSS: dc:creator, then author; Atom: author/name (then author text). Plain text.
  for a in [fields.dcCreator, fields.author, fields.itunesAuthor]:
    if a == nil: continue
    let nameNode = a.child("name")
    let text = sanitizeToPlainText((if nameNode != nil: nameNode else: a).textOf).strip()
    if text.len > 0: return text

proc htmlOf(texts: openArray[string]): string =
  ## Raw markup of the first of `texts` (element texts) that has any, cut to MaxHtmlBytes on a UTF-8 boundary.
  for text in texts:
    if text.strip.len > 0: return cutUtf8(text, MaxHtmlBytes)

proc geoOf(fields: ItemFields): tuple[ok: bool, lat, lon: float] =
  ## Explicit coordinates of an item: <georss:point>lat lon</georss:point> or <geo:lat>/<geo:long|geo:lon>.
  ## Anything unparsable or outside the valid range counts as "none".
  var lat, lon: float
  try:
    let point = fields.georssPoint
    if point != nil:
      let nums = point.textOf.splitWhitespace()
      if nums.len >= 2:
        lat = parseFloat(nums[0].replace(",", "."))
        lon = parseFloat(nums[1].replace(",", "."))
        result.ok = true
    if not result.ok:
      let la = fields.geoLat
      var lo = fields.geoLong
      if lo == nil: lo = fields.geoLon
      if la != nil and lo != nil:
        lat = parseFloat(la.textOf.strip().replace(",", "."))
        lon = parseFloat(lo.textOf.strip().replace(",", "."))
        result.ok = true
  except ValueError:
    result.ok = false
  if result.ok and (lat != lat or lon != lon or lat < -90.0 or lat > 90.0 or lon < -180.0 or lon > 180.0): result.ok = false
  if result.ok: (result.lat, result.lon) = (lat, lon)

proc categoriesOf(node: XmlNode): seq[string] =
  ## <category>text</category> (RSS) or <category term="..."/> (Atom), as plain text.
  for category in node.findAll("category"):
    var text = sanitizeToPlainText(category.textOf)
    if text.len == 0: text = category.attr("term").strip()
    if text.len > 0: result.add text

proc atomLinkOf(entry: XmlNode): XmlNode =
  ## The entry's article link: rel="alternate" (or no rel) with an href, not
  ## the first <link> of whatever kind (self / replies / enclosure come first in some feeds).
  var fallback: XmlNode = nil
  for link in entry.findAll("link"):
    if link.attr("href").len == 0: continue
    let rel = link.attr("rel")
    if rel.len == 0 or rel == "alternate": return link
    if fallback == nil and rel notin ["self", "replies", "enclosure", "edit", "related"]: fallback = link
  fallback

proc parseRssHeadlines*(channel: XmlNode, itemsFrom: XmlNode = nil, keepHtml = false): seq[FeedItem] =
  ## Flattens an RSS <channel>'s <item>s into our FeedItem type, tagging
  ## every item with the channel's title (used for the bold prefix and for
  ## grouping in the ticker).
  result = @[]
  let feedTitle = channel.child("title").textOf
  # RSS 1.0 (rdf:RDF) keeps the <item>s next to the <channel>, not inside it
  for item in (if itemsFrom != nil: itemsFrom else: channel).findAll("item"):
    let fields = fieldsOf(item)
    let geo = geoOf(fields)
    # each element's text once: the content is needed for body, html and the lead image
    let content = fields.contentEncoded.textOf
    let description = fields.description.textOf
    result.add(FeedItem(
      hasGeo: geo.ok, geoLat: geo.lat, geoLon: geo.lon, categories: categoriesOf(item),
      title: sanitizeToPlainText(fields.title.textOf),
      link: fields.link.textOf.strip(),   # textOf: links in <![CDATA[..]]> (taz, Handelsblatt) are invisible to innerText
      summary: sanitizeToPlainText(description),
      body: fullContentOf(content),
      author: authorOf(fields),
      html: (if keepHtml: htmlOf([content, description]) else: ""),
      imageUrl: imageUrlOf(item, [content, description]),
      feedTitle: feedTitle,
      published: (if fields.pubDate != nil: fields.pubDate.textOf.strip()
                  elif fields.dcDate != nil: fields.dcDate.textOf.strip() else: ""),
      guid: (if fields.guid != nil: fields.guid.textOf else: "")
    ))

proc firstText(nodes: openArray[XmlNode]): string =
  ## Stripped text of the first of `nodes` that has any ("" if none).
  for node in nodes:
    let text = node.textOf.strip()
    if text.len > 0: return text

proc parseAtomHeadlines*(root: XmlNode, keepHtml = false): seq[FeedItem] =
  ## Same as parseRssHeadlines but for an Atom <feed>'s <entry>s. Atom
  ## entries aren't required to have <published>, so fall back to <updated>
  ## and then to the Atom 0.3 names <issued>, <modified>, <created>.
  result = @[]
  let feedTitle = root.child("title").textOf
  for entry in root.findAll("entry"):
    let fields = fieldsOf(entry)
    let link = atomLinkOf(entry)
    let geo = geoOf(fields)
    let content = fields.content.textOf
    let summary = fields.summary.textOf
    result.add(FeedItem(
      hasGeo: geo.ok, geoLat: geo.lat, geoLon: geo.lon, categories: categoriesOf(entry),
      title: sanitizeToPlainText(fields.title.textOf),
      link: (if link != nil: link.attr("href").strip() else: ""),
      summary: sanitizeToPlainText(summary),
      body: fullContentOf(content),
      author: authorOf(fields),
      html: (if keepHtml: htmlOf([content, summary]) else: ""),
      imageUrl: imageUrlOf(entry, [content, summary]),
      feedTitle: feedTitle,
      published: firstText([fields.published, fields.updated, fields.issued, fields.modified, fields.created]),
      guid: (if fields.id != nil: fields.id.textOf else: "")
    ))
