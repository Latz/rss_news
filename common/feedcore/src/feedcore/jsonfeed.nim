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
  for ch in text:
    if inString:
      if escaped: escaped = false
      elif ch == '\\': escaped = true
      elif ch == '"': inString = false
    elif ch == '"': inString = true
    elif ch == '{' or ch == '[':
      inc depth
      if depth > MaxJsonDepth: return false
    elif ch == '}' or ch == ']':
      dec depth
  true

proc strOf(node: JsonNode, key: string): string =
  ## The string value of `key`; a number (some feeds use numeric ids) is written out; anything else "".
  let value = node{key}
  if value == nil: return ""
  case value.kind
  of JString: value.str.strip()
  of JInt: $value.num
  else: ""

proc imageOf(item: JsonNode, html: string): string =
  for key in ["image", "banner_image"]:
    let url = cleanImageUrl(item.strOf(key))
    if url.len > 0: return url
  let attachments = item{"attachments"}
  if attachments != nil and attachments.kind == JArray:
    for attachment in attachments:
      if attachment.kind == JObject and attachment.strOf("mime_type").toLowerAscii().startsWith("image/"):
        let url = cleanImageUrl(attachment.strOf("url"))
        if url.len > 0: return url
  cleanImageUrl(firstImageSrc(html))

proc isJsonFeedBody*(body: string): bool =
  ## True for a JSON object that looks like a JSON Feed (cheap check, no full parse).
  body.contains("jsonfeed.org") or (body.contains("\"items\"") and body.contains("\"title\""))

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
  let version = root.strOf("version")
  let items = root{"items"}
  if items == nil or items.kind != JArray or
     (not version.contains("jsonfeed.org") and root.strOf("title").len == 0):
    return (false, "not a feed: JSON (not a JSON Feed)", @[])

  let feedTitle = sanitizeToPlainText(root.strOf("title"))
  for item in items:
    if item.kind != JObject: continue
    let html = item.strOf("content_html")
    let text = item.strOf("content_text")
    let content = if html.len > 0: sanitizeToPlainText(html) else: sanitizeToPlainText(text)
    var summary = sanitizeToPlainText(item.strOf("summary"))
    if summary.len == 0: summary = cutUtf8(content, DerivedSummaryBytes)
    var link = item.strOf("url")
    if link.len == 0: link = item.strOf("external_url")
    var published = item.strOf("date_published")
    if published.len == 0: published = item.strOf("date_modified")
    var feedItem = FeedItem(
      title: sanitizeToPlainText(item.strOf("title")), link: link, summary: summary,
      body: cutUtf8(content, MaxBodyBytes), imageUrl: imageOf(item, html), feedTitle: feedTitle,
      published: published, guid: item.strOf("id"))
    let tags = item{"tags"}
    if tags != nil and tags.kind == JArray:
      for tag in tags:
        if tag.kind == JString:
          let name = sanitizeToPlainText(tag.str)
          if name.len > 0: feedItem.categories.add name
    result.items.add feedItem
  result.ok = true
