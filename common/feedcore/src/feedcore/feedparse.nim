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
    template keepFirst(field: untyped) =
      if result.field == nil: result.field = child
    case child.tag
    of "title": keepFirst(title)
    of "link": keepFirst(link)
    of "description": keepFirst(description)
    of "content:encoded": keepFirst(contentEncoded)
    of "content": keepFirst(content)
    of "summary": keepFirst(summary)
    of "pubDate": keepFirst(pubDate)
    of "dc:date": keepFirst(dcDate)
    of "guid": keepFirst(guid)
    of "id": keepFirst(id)
    of "published": keepFirst(published)
    of "updated": keepFirst(updated)
    of "issued": keepFirst(issued)
    of "modified": keepFirst(modified)
    of "created": keepFirst(created)
    of "georss:point": keepFirst(georssPoint)
    of "geo:lat": keepFirst(geoLat)
    of "geo:long": keepFirst(geoLong)
    of "geo:lon": keepFirst(geoLon)
    of "dc:creator": keepFirst(dcCreator)
    of "author": keepFirst(author)
    of "itunes:author": keepFirst(itunesAuthor)
    else: discard

proc isImageType(mime: string): bool = mime.toLowerAscii().startsWith("image/")

proc hasImageExtension(url: string): bool =
  let path = url.toLowerAscii().split('?')[0]
  path.endsWith(".jpg") or path.endsWith(".jpeg") or path.endsWith(".png") or path.endsWith(".gif")

type ImageSource = enum fromEnclosure, fromEnclosureLink, fromMediaContent, fromMediaThumbnail

proc collectImages(node: XmlNode, firstUrlPerSource: var array[ImageSource, string]) =
  ## The first usable URL of each kind among all descendants of `node`, in document order (as
  ## findAll per kind would find them, in one walk).
  for child in node.items:
    if child.kind != xnElement: continue
    case child.tag
    of "enclosure":
      if firstUrlPerSource[fromEnclosure].len == 0 and isImageType(child.attr("type")):
        firstUrlPerSource[fromEnclosure] = cleanImageUrl(child.attr("url"))
    of "link":
      if firstUrlPerSource[fromEnclosureLink].len == 0 and child.attr("rel") == "enclosure" and isImageType(child.attr("type")):
        firstUrlPerSource[fromEnclosureLink] = cleanImageUrl(child.attr("href"))
    of "media:content":
      if firstUrlPerSource[fromMediaContent].len == 0:
        let url = cleanImageUrl(child.attr("url"))
        if url.len > 0 and child.attr("medium") != "video" and
           (child.attr("medium") == "image" or isImageType(child.attr("type")) or hasImageExtension(url)):
          firstUrlPerSource[fromMediaContent] = url
    of "media:thumbnail":
      if firstUrlPerSource[fromMediaThumbnail].len == 0:
        firstUrlPerSource[fromMediaThumbnail] = cleanImageUrl(child.attr("url"))
    else: discard
    if firstUrlPerSource[fromEnclosure].len > 0: return  # the first kind wins anyway
    collectImages(child, firstUrlPerSource)

proc imageUrlOf(node: XmlNode, htmlCandidates: openArray[string]): string =
  ## The article's lead image: an image <enclosure> / Atom enclosure link, media:content,
  ## media:thumbnail, else the first <img> of the item's HTML (content, then description).
  var firstUrlPerSource: array[ImageSource, string]
  collectImages(node, firstUrlPerSource)
  for url in firstUrlPerSource:
    if url.len > 0: return url
  for htmlText in htmlCandidates:
    let url = cleanImageUrl(firstImageSrc(htmlText))
    if url.len > 0: return url
  ""

const ThumbMinWidth* = 320   ## thumbUrlOf: the smallest variant at least this wide

proc collectSizedImages(node: XmlNode, sized: var seq[tuple[url: string, width: int]], thumbnail: var string) =
  ## media:content images with a width, and the first media:thumbnail, among all descendants of `node`.
  for child in node.items:
    if child.kind != xnElement: continue
    if child.tag in ["media:content", "media:thumbnail"] and child.attr("medium") != "video":
      let url = cleanImageUrl(child.attr("url"))
      if url.len > 0:
        if child.tag == "media:thumbnail" and thumbnail.len == 0: thumbnail = url
        var width = 0
        try: width = parseInt(child.attr("width").strip())
        except ValueError: discard
        if width > 0 and (child.tag == "media:thumbnail" or child.attr("medium") == "image" or
                          isImageType(child.attr("type")) or hasImageExtension(url)):
          sized.add (url, width)
    collectSizedImages(child, sized, thumbnail)

proc thumbUrlOf(node: XmlNode, imageUrl: string): string =
  ## A variant of the lead image for thumbnails: the smallest one offered with a width of at least ThumbMinWidth
  ## (Guardian lists 140, 460 and 700: 460), else the media:thumbnail (Ars Technica: a 500x500 crop of a much larger
  ## original). "" when there is nothing other than imageUrl itself.
  var sized: seq[tuple[url: string, width: int]]
  var thumbnail = ""
  collectSizedImages(node, sized, thumbnail)
  var best = -1
  for i, candidate in sized:
    if candidate.width >= ThumbMinWidth and (best < 0 or candidate.width < sized[best].width): best = i
  result = if best >= 0: sized[best].url else: thumbnail
  if result == imageUrl: result = ""

proc fullContentOf(text: string): string =
  ## Plain text of an item's full content (the element's text), cut to MaxBodyBytes on a UTF-8 boundary.
  if text.len == 0: return ""
  sanitizeToPlainText(text, MaxBodyBytes)

proc authorOf(fields: ItemFields): string =
  ## RSS: dc:creator, then author; Atom: author/name (then author text). Plain text.
  for authorNode in [fields.dcCreator, fields.author, fields.itunesAuthor]:
    if authorNode == nil: continue
    let nameNode = authorNode.child("name")
    let authorName = sanitizeToPlainText((if nameNode != nil: nameNode else: authorNode).textOf).strip()
    if authorName.len > 0: return authorName

proc htmlOf(texts: openArray[string]): string =
  ## Raw markup of the first of `texts` (element texts) that has any, cut to MaxHtmlBytes on a UTF-8 boundary.
  for text in texts:
    if text.strip.len > 0: return cutUtf8(text, MaxHtmlBytes)

proc geoOf(fields: ItemFields): tuple[ok: bool, lat, lon: float] =
  ## Explicit coordinates of an item: <georss:point>lat lon</georss:point> or <geo:lat>/<geo:long|geo:lon>.
  ## Anything unparsable or outside the valid range counts as "none".
  var lat, lon: float
  try:
    let pointNode = fields.georssPoint
    if pointNode != nil:
      let coordinates = pointNode.textOf.splitWhitespace()
      if coordinates.len >= 2:
        lat = parseFloat(coordinates[0].replace(",", "."))
        lon = parseFloat(coordinates[1].replace(",", "."))
        result.ok = true
    if not result.ok:
      let latNode = fields.geoLat
      var lonNode = fields.geoLong
      if lonNode == nil: lonNode = fields.geoLon
      if latNode != nil and lonNode != nil:
        lat = parseFloat(latNode.textOf.strip().replace(",", "."))
        lon = parseFloat(lonNode.textOf.strip().replace(",", "."))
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
  var fallbackLink: XmlNode = nil
  for link in entry.findAll("link"):
    if link.attr("href").len == 0: continue
    let linkRel = link.attr("rel")
    if linkRel.len == 0 or linkRel == "alternate": return link
    if fallbackLink == nil and linkRel notin ["self", "replies", "enclosure", "edit", "related"]: fallbackLink = link
  fallbackLink

proc parseRssHeadlines*(channel: XmlNode, itemsFrom: XmlNode = nil, keepHtml = false): seq[FeedItem] =
  ## Flattens an RSS <channel>'s <item>s into our FeedItem type, tagging
  ## every item with the channel's title (used for the bold prefix and for
  ## grouping in the ticker).
  result = @[]
  let feedTitle = channel.child("title").textOf
  # RSS 1.0 (rdf:RDF) keeps the <item>s next to the <channel>, not inside it
  for item in (if itemsFrom != nil: itemsFrom else: channel).findAll("item"):
    let fields = fieldsOf(item)
    let coordinates = geoOf(fields)
    # each element's text once: the content is needed for body, html and the lead image
    let content = fields.contentEncoded.textOf
    let description = fields.description.textOf
    let image = imageUrlOf(item, [content, description])
    result.add(FeedItem(
      hasGeo: coordinates.ok, geoLat: coordinates.lat, geoLon: coordinates.lon, categories: categoriesOf(item),
      title: sanitizeToPlainText(fields.title.textOf),
      link: httpLinkOnly(fields.link.textOf.strip()),   # textOf: links in <![CDATA[..]]> (taz, Handelsblatt) are invisible to innerText
      summary: sanitizeToPlainText(description),
      body: fullContentOf(content),
      author: authorOf(fields),
      html: (if keepHtml: htmlOf([content, description]) else: ""),
      imageUrl: image,
      thumbUrl: thumbUrlOf(item, image),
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
    let coordinates = geoOf(fields)
    let content = fields.content.textOf
    let summary = fields.summary.textOf
    let image = imageUrlOf(entry, [content, summary])
    result.add(FeedItem(
      hasGeo: coordinates.ok, geoLat: coordinates.lat, geoLon: coordinates.lon, categories: categoriesOf(entry),
      title: sanitizeToPlainText(fields.title.textOf),
      link: (if link != nil: httpLinkOnly(link.attr("href").strip()) else: ""),
      summary: sanitizeToPlainText(summary),
      body: fullContentOf(content),
      author: authorOf(fields),
      html: (if keepHtml: htmlOf([content, summary]) else: ""),
      imageUrl: image,
      thumbUrl: thumbUrlOf(entry, image),
      feedTitle: feedTitle,
      published: firstText([fields.published, fields.updated, fields.issued, fields.modified, fields.created]),
      guid: (if fields.id != nil: fields.id.textOf else: "")
    ))
