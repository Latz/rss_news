## JSON Feed (https://jsonfeed.org, versions 1 and 1.1) -> FeedItem. The date,
## ordering and capping steps are shared with RSS/Atom and live in feedbody.nim,
## which calls this module when a body starts with '{'.

import std/[json, strutils]
import ./types
import ./htmlsanitize

const
  MaxJsonDepth = 64          # parseJson recurses; a hostile "[[[[..." would overflow the stack
  DerivedSummaryBytes = 500  # summary taken from the content when the item has no "summary"

type JsonFeedResult* = tuple[ok: bool, error: string, items: seq[FeedItem]]

proc nestingOk(text: string): bool =
  ## False when brackets nest deeper than MaxJsonDepth (strings are skipped).
  var depth = 0
  var inString = false
  var escaped = false
  for character in text:
    if inString:
      if escaped: escaped = false
      elif character == '\\': escaped = true
      elif character == '"': inString = false
    elif character == '"': inString = true
    elif character in {'{', '['}:
      inc depth
      if depth > MaxJsonDepth: return false
    elif character in {'}', ']'}:
      dec depth
  true

proc stringField(node: JsonNode, key: string): string =
  ## The string value of `key`; a number (some feeds use numeric ids) is written out; anything else "".
  let value = node{key}
  if value == nil: return ""
  case value.kind
  of JString: value.str.strip()
  of JInt: $value.num
  else: ""

proc imageOf(item: JsonNode, contentHtml: string): string =
  for key in ["image", "banner_image"]:
    let url = cleanImageUrl(item.stringField(key))
    if url.len > 0: return url
  let attachments = item{"attachments"}
  if attachments != nil and attachments.kind == JArray:
    for attachment in attachments:
      if attachment.kind == JObject and attachment.stringField("mime_type").toLowerAscii().startsWith("image/"):
        let url = cleanImageUrl(attachment.stringField("url"))
        if url.len > 0: return url
  cleanImageUrl(firstImageSrc(contentHtml))

proc isJsonFeedBody*(body: string): bool =
  ## True for a JSON object that looks like a JSON Feed (cheap check, no full parse).
  body.contains("jsonfeed.org") or (body.contains("\"items\"") and body.contains("\"title\""))

proc categoriesOf(item: JsonNode): seq[string] =
  let tagsNode = item{"tags"}
  if tagsNode == nil or tagsNode.kind != JArray: return
  for tag in tagsNode:
    if tag.kind != JString: continue
    let categoryName = sanitizeToPlainText(tag.str)
    if categoryName.len > 0: result.add categoryName

proc feedItemOf(item: JsonNode, feedTitle: string): FeedItem =
  let contentHtml = item.stringField("content_html")
  let contentText = item.stringField("content_text")
  let content = if contentHtml.len > 0: sanitizeToPlainText(contentHtml) else: sanitizeToPlainText(contentText)
  var summary = sanitizeToPlainText(item.stringField("summary"))
  if summary.len == 0: summary = cutUtf8(content, DerivedSummaryBytes)
  var link = item.stringField("url")
  if link.len == 0: link = item.stringField("external_url")
  var published = item.stringField("date_published")
  if published.len == 0: published = item.stringField("date_modified")
  result = FeedItem(
    title: sanitizeToPlainText(item.stringField("title")), link: httpLinkOnly(link), summary: summary,
    body: cutUtf8(content, MaxBodyBytes), imageUrl: imageOf(item, contentHtml), feedTitle: feedTitle,
    published: published, guid: item.stringField("id"), categories: categoriesOf(item))

proc parseJsonFeedItems*(body: string): JsonFeedResult =
  ## Never raises. `ok` is false with a reason when the body is no JSON Feed.
  if not nestingOk(body):
    return (false, "invalid JSON: nested too deeply", @[])
  var root: JsonNode
  try:
    root = parseJson(body)
  except CatchableError as err:
    return (false, "invalid JSON: " & err.msg.splitLines()[0], @[])
  if root.kind != JObject:
    return (false, "not a feed: JSON (not a JSON Feed)", @[])
  let declaredVersion = root.stringField("version")
  let itemsNode = root{"items"}
  if itemsNode == nil or itemsNode.kind != JArray or
     (not declaredVersion.contains("jsonfeed.org") and root.stringField("title").len == 0):
    return (false, "not a feed: JSON (not a JSON Feed)", @[])

  let feedTitle = sanitizeToPlainText(root.stringField("title"))
  for item in itemsNode:
    if item.kind == JObject: result.items.add feedItemOf(item, feedTitle)
  result.ok = true
