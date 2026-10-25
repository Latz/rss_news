## Minimal RSS 2.0 / Atom item parsing, working directly off an XmlNode tree
## the caller has already parsed and validated (see fetcher.nim's
## parseFeedBody). Deliberately in-repo instead of using feednim's
## parseRSS/parseAtom: feednim's <summary>/<description> extraction
## (innerText) silently drops CDATA-wrapped text (Nim's xmltree.innerText
## only handles xnText/xnEntity/xnElement, not xnCData), which left
## Headline.summary empty -- and therefore the ticker's hover tooltip
## empty -- for any feed that CDATA-wraps its summary (e.g. heise's Atom
## feed). feednim's own CDATA handling elsewhere also does an unchecked
## content[0..8] slice that raises an uncatchable IndexDefect on text under
## 9 characters. textOf below fixes both by extracting text structurally
## (by XmlNode kind) instead of by slicing/prefix-sniffing the rendered string.
import std/[xmltree, strutils]
import ../model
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

proc parseRssHeadlines*(channel: XmlNode): seq[Headline] =
  ## Flattens an RSS <channel>'s <item>s into our Headline type, tagging
  ## every item with the channel's title (used for the bold prefix and for
  ## grouping in the ticker).
  result = @[]
  let feedTitle = channel.child("title").textOf
  for item in channel.findAll("item"):
    # optional elements are nil-checked; title/description go through the sanitizer
    # (HTML -> plain text), link/pubDate are trimmed text (textOf, so CDATA counts)
    result.add(Headline(
      title: sanitizeToPlainText(item.child("title").textOf),
      link: item.child("link").textOf.strip(),
      summary: sanitizeToPlainText(item.child("description").textOf),
      feedTitle: feedTitle,
      published: item.child("pubDate").textOf.strip(),
      guid: (if item.child("guid") != nil: item.child("guid").textOf else: "")
    ))

proc parseAtomHeadlines*(root: XmlNode): seq[Headline] =
  ## Same as parseRssHeadlines but for an Atom <feed>'s <entry>s. Atom
  ## entries aren't required to have <published>, so fall back to <updated>
  ## (which is required) when it's missing.
  result = @[]
  let feedTitle = root.child("title").textOf
  for entry in root.findAll("entry"):
    # Atom carries the URL in <link href="..."> rather than as element text
    let link = entry.child("link")
    let published = entry.child("published")
    let updated = entry.child("updated")
    let id = entry.child("id")
    result.add(Headline(
      title: sanitizeToPlainText(entry.child("title").textOf),
      link: (if link != nil: link.attr("href") else: ""),
      summary: sanitizeToPlainText(entry.child("summary").textOf),
      feedTitle: feedTitle,
      published: (if published != nil and published.textOf.len > 0: published.textOf
                  elif updated != nil: updated.textOf else: ""),
      guid: (if id != nil: id.textOf else: "")
    ))
