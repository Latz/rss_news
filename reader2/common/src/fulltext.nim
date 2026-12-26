## Full text of an article page: the readable paragraphs without navigation, boilerplate and scripts
## (a small Readability-like extractor), and its cache in the reader database.
import std/[strutils, uri]
import feedcore/[charset, htmlsanitize]
import store/store

const
  MaxImages* = 6    # per story: the lead image and the first pictures of the article
  ImageMarker* = "\x1Eimg:"   ## starts a paragraph of extractText that stands for a picture (its address follows)
  MinChars* = 200   # less than this is a teaser or a JavaScript page: the feed text is shown instead
  Dropped = ["script", "style", "noscript", "template", "svg", "nav", "header", "footer", "aside", "form", "button",
             "figure", "select", "iframe", "audio", "video"]
  BlockTags = ["p", "div", "li", "br", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "tr", "section", "ul", "ol", "hr"]
  Bullet* = "• "        ## starts a paragraph that is an item of an unordered list (an ordered one starts with "1. ")
  QuoteMark* = "> "     ## starts a paragraph inside a <blockquote>
  Rule* = "———"         ## a paragraph that stands for <hr>
  # inline styles in extractText's paragraphs: control characters (kept by sanitizeToPlainText) where the tags were
  BoldOn* = '\x11'
  BoldOff* = '\x12'
  ItalicOn* = '\x13'
  ItalicOff* = '\x14'
  UnderlineOn* = '\x15'
  UnderlineOff* = '\x16'
  StrikeOn* = '\x17'
  StrikeOff* = '\x18'
  CodeOn* = '\x19'
  CodeOff* = '\x1A'
  LinkOn* = '\x1B'
  LinkOff* = '\x1C'
  StyleMarks* = {'\x11' .. '\x1C'}
  HeadingMark* = '\x1D'   ## starts a paragraph that is a heading (<h1>-<h6>)
  PreMark* = '\x1F'       ## starts a <pre> paragraph and each of its lines (kept as they are, not wrapped)
  InlineStyles = [("b", BoldOn), ("strong", BoldOn), ("i", ItalicOn), ("em", ItalicOn), ("u", UnderlineOn),
                  ("s", StrikeOn), ("del", StrikeOn), ("strike", StrikeOn), ("code", CodeOn), ("kbd", CodeOn),
                  ("samp", CodeOn), ("a", LinkOn)]
  Headings = ["h1", "h2", "h3", "h4", "h5", "h6"]

proc preferPage*(feed, page: string): bool =
  ## The page text is shown instead of the feed text: when it is longer, or nearly as long and the feed text is one flat
  ## line (the daemon collapses its paragraphs; the page text has them).
  page.len > feed.len or (page.len * 10 >= feed.len * 7 and '\n' notin feed)

proc plainText*(text: string): string =
  ## extractText's text without the style and heading marks, the lines of a <pre> on lines of their own (for a display
  ## that shows no styles).
  for c in text:
    if c == PreMark:
      if result.len > 0 and result[^1] != '\n': result.add '\n'
    elif c notin StyleMarks and c != HeadingMark: result.add c

proc attrValue(tag, lowerTag, name: string): string =
  ## The value of attribute `name` in one tag ("" if missing); `src` does not match `data-src`.
  let wanted = name & "="
  var at = lowerTag.find(wanted)
  while at > 0 and lowerTag[at - 1] notin {' ', '\t', '\n', '\r', '<'}: at = lowerTag.find(wanted, at + 1)
  if at < 0: return ""
  let start = at + wanted.len
  if start < tag.len and tag[start] in {'"', '\''}:
    let stop = tag.find(tag[start], start + 1)
    return if stop < 0: "" else: tag[start + 1 ..< stop]
  var stop = start
  while stop < tag.len and tag[stop] notin {' ', '>', '\t', '\n', '\r'}: inc stop
  tag[start ..< stop]

proc tagNameEnd(lower: string, nameStart: int): int =
  result = nameStart
  while result < lower.len and lower[result] in {'a'..'z', '0'..'9'}: inc result

proc tagReplacement(name: string, closing: bool): string =
  ## What markStyles writes for a tag; "" = the tag stays.
  if not closing and name in ["td", "th"]: return " | "   # table cells of a row: " | " between them
  for (tag, on) in InlineStyles:
    if name == tag: return $(if closing: char(ord(on) + 1) else: on)

proc markStyles(chunk, lower: string, hrefs: var seq[string]): string =
  ## `chunk` with each <b>/<strong>, <i>/<em>, <u> tag (and its end tag) replaced by its style mark. The href of each
  ## <a> (raw, "" if none) is added to `hrefs`, one per LinkOn.
  var at = 0
  while at < chunk.len:
    let lt = chunk.find('<', at)
    if lt < 0:
      result.add chunk[at .. ^1]
      break
    result.add chunk[at ..< lt]
    let closing = lt + 1 < chunk.len and chunk[lt + 1] == '/'
    let nameStart = if closing: lt + 2 else: lt + 1
    let nameEnd = tagNameEnd(lower, nameStart)
    let name = lower[nameStart ..< nameEnd]
    let replacement = tagReplacement(name, closing)
    let gt = chunk.find('>', nameEnd)
    if replacement.len == 0 or gt < 0:
      result.add '<'
      at = lt + 1
      continue
    result.add replacement
    if name == "a" and not closing: hrefs.add attrValue(chunk[lt .. gt], lower[lt .. gt], "href")
    at = gt + 1

proc pageCharset(contentType, html: string): string =
  ## Content-Type header or BOM first, else <meta charset=...> / <meta http-equiv ... charset=...> in the head.
  result = detectCharset(contentType, html)
  if result.len > 0: return
  let head = html[0 ..< min(html.len, 4096)].toLowerAscii()
  var at = head.find("charset=")
  if at < 0: return
  at += "charset=".len
  while at < head.len and head[at] in {'"', '\'', ' '}: inc at
  while at < head.len and head[at] in {'a'..'z', '0'..'9', '-', '_'}:
    result.add head[at]; inc at

proc commentEnd(html: string, start: int): int =
  ## Index after the `-->` of the comment that opens at `start`; html.len if unclosed.
  let stop = html.find("-->", start + 4)
  if stop < 0: html.len else: stop + 3

proc addAttributes(target: var string, html: string, at: var int) =
  ## Copies a tag from behind its name up to its `>` (not included), `<` and `>` in quoted values as entities.
  var afterEquals = false
  while at < html.len and html[at] != '>':
    let c = html[at]
    if afterEquals and c in {'"', '\''}:
      let close = html.find(c, at + 1)
      let next = if close < 0: html.len else: close + 1
      target.add html[at ..< next].multiReplace(("<", "&lt;"), (">", "&gt;"))
      at = next
      afterEquals = false
      continue
    afterEquals = c == '=' or (afterEquals and c in Whitespace)
    target.add c
    inc at

proc rawTextEnd(html, name: string, start: int): int =
  ## Index of the `</name` that ends the body of a <script> / <style>; html.len if unclosed.
  result = html.find("</", start)
  while result >= 0 and cmpIgnoreCase(html[result + 2 ..< min(html.len, result + 2 + name.len)], name) != 0:
    result = html.find("</", result + 2)
  if result < 0: result = html.len

proc escapeAttrBrackets*(html: string): string =
  ## `<` and `>` inside quoted attribute values as entities: the tag scanners here and in sanitizeToPlainText cut at the
  ## first `>`. Wikipedia (Parsoid) keeps whole wikitext with `<ref>` / `<br/>` in its `data-mw` attributes.
  ## Comments and the bodies of <script> / <style> are copied as they are.
  result = newStringOfCap(html.len)
  var at = 0
  while at < html.len:
    let lt = html.find('<', at)
    if lt < 0 or lt + 1 >= html.len:
      result.add html[at .. ^1]; return
    result.add html[at ..< lt]
    if html.continuesWith("!--", lt + 1):
      at = commentEnd(html, lt)
      result.add html[lt ..< at]; continue
    if html[lt + 1] notin Letters:
      result.add '<'; at = lt + 1; continue
    at = lt + 1
    while at < html.len and html[at] in IdentChars: inc at
    let name = html[lt + 1 ..< at].toLowerAscii()
    result.add html[lt ..< at]
    result.addAttributes(html, at)
    if name in ["script", "style"] and at < html.len:   # raw text up to its end tag: no attributes in there
      let next = rawTextEnd(html, name, at)
      result.add html[at ..< next]; at = next

proc tagStart(lower: string, name: string, pos: int): int =
  ## Next `<name` followed by a delimiter (so `<a` does not match `<article`), or -1.
  var at = pos
  while true:
    at = lower.find("<" & name, at)
    if at < 0: return -1
    let next = at + 1 + name.len
    if next >= lower.len or lower[next] in {' ', '>', '/', '\t', '\n', '\r'}: return at
    inc at

proc elementEnd(lower, name: string, start: int): int =
  ## Index after the `</name>` closing the element opened at `start` (same-name nesting counted); lower.len if unclosed.
  var depth = 0
  var at = start
  while true:
    let open = tagStart(lower, name, at + 1)
    let close = lower.find("</" & name, at + 1)
    if close < 0: return lower.len
    if open >= 0 and open < close:
      inc depth; at = open
    else:
      let gt = lower.find('>', close)
      if depth == 0: return (if gt < 0: lower.len else: gt + 1)
      dec depth; at = close

proc inner(html, lower, name: string): (string, string) =
  ## The element `name` (first one) with its tags, or ("", "") if the page has none.
  let start = tagStart(lower, name, 0)
  if start < 0: return ("", "")
  let stop = elementEnd(lower, name, start)
  (html[start ..< stop], lower[start ..< stop])

proc bestInner(html, lower, name: string): (string, string, int) =
  ## Of all top-level elements `name` the one with the most text, plus how many there are. A page can hold many
  ## <article> elements (teaser cards, related stories, comments); the first is not necessarily the article.
  var at = 0
  var best = -1
  while true:
    let start = tagStart(lower, name, at)
    if start < 0: break
    let stop = elementEnd(lower, name, start)
    let chars = sanitizeToPlainText(html[start ..< stop]).len
    inc result[2]
    if chars > best:
      best = chars
      result[0] = html[start ..< stop]
      result[1] = lower[start ..< stop]
    at = stop

proc byClass(html, lower, word: string): (string, string) =
  ## The first element whose tag (class attribute) holds `word`, with its tags; ("", "") if there is none. GitHub keeps
  ## the text of a release, README or issue in `markdown-body`, the rest of its pages are interface texts.
  var at = lower.find(word)
  while at >= 0:
    let open = lower.rfind('<', 0, at)
    if open >= 0 and lower.find('>', open) > at and lower[open + 1] in {'a'..'z'}:
      var nameEnd = open + 1
      while nameEnd < lower.len and lower[nameEnd] in {'a'..'z', '0'..'9'}: inc nameEnd
      let stop = elementEnd(lower, lower[open + 1 ..< nameEnd], open)
      return (html[open ..< stop], lower[open ..< stop])
    at = lower.find(word, at + 1)

proc dropElements(html, lower: var string, names: openArray[string]) =
  for name in names:
    var at = 0
    while true:
      let start = tagStart(lower, name, at)
      if start < 0: break
      let stop = elementEnd(lower, name, start)
      html.delete(start ..< stop); lower.delete(start ..< stop)
      at = start

proc linkTextLen(html, lower: string): int =
  var at = 0
  while true:
    let start = tagStart(lower, "a", at)
    if start < 0: return
    let stop = elementEnd(lower, "a", start)
    result += sanitizeToPlainText(html[start ..< stop]).len
    at = stop

proc absoluteLink(baseUrl, src: string): string =
  ## An http(s) address for a link reference; "" for inline data, mailto:, javascript: and anything unusable.
  let value = src.strip().replace("&amp;", "&")
  if value.len == 0 or value.startsWith("data:"): return ""
  try: result = $combine(parseUri(baseUrl), parseUri(value))
  except CatchableError: return ""
  let lower = result.toLowerAscii()
  if not (lower.startsWith("http://") or lower.startsWith("https://")): result = ""

proc absoluteImage(baseUrl, src: string): string =
  ## absoluteLink for an image: SVG is left out too.
  result = absoluteLink(baseUrl, src)
  if ".svg" in result.toLowerAscii(): result = ""

proc digitsStart(stem: string, stop: int): int =
  ## Where the digits that end before `stop` begin; `stop` if there are none.
  result = stop
  while result > 0 and stem[result - 1] in Digits: dec result

proc withoutSizeSuffix(stem: string): string =
  ## WordPress names its resized and cropped copies `name-1152x648.png`, some CDNs add `-<digits>` after that:
  ## "name-1152x648-1793391748" and "name-640x422" are both "name".
  var heightEnd = stem.len
  let last = digitsStart(stem, heightEnd)
  if last > 0 and last < heightEnd and stem[last - 1] == '-' and (last < 2 or stem[last - 2] in Digits):   # "-<digits>" after a size
    heightEnd = last - 1
  let heightStart = digitsStart(stem, heightEnd)
  if heightStart == heightEnd or heightStart == 0 or stem[heightStart - 1] != 'x': return stem
  let widthEnd = heightStart - 1
  let widthStart = digitsStart(stem, widthEnd)
  if widthStart == widthEnd or widthStart == 0 or stem[widthStart - 1] != '-': return stem
  stem[0 ..< widthStart - 1]

proc wixMedia*(url: string): string =
  ## A Wix picture without its transform (`/v1/fit/w_1000,…/file.png`, `/v1/fill/w_980,…/name.jpg`): the original
  ## `…/media/<id>`; "" for any other address.
  const Marker = "wixstatic.com/media/"
  let start = url.find(Marker)
  if start < 0: return ""
  let idEnd = url.find({'/', '?', '#'}, start + Marker.len)
  if idEnd < 0: url else: url[0 ..< idEnd]

proc wixSharp(url: string): string =
  ## Wix pages carry a blurred 147 px placeholder (`/v1/fill/w_147,h_98,…,blur_2,…/name`) in `src` and load the real
  ## picture by script: the same picture at 1200 px, same proportions, no blur.
  # shortcut: only Wix; other lazy loaders keep their placeholder, add them when a page needs it
  result = url
  const Fill = "/v1/fill/w_"
  let start = url.find(Fill)
  if wixMedia(url).len == 0 or start < 0: return
  let nameStart = url.find('/', start + Fill.len)
  if nameStart < 0 or "blur_" notin url[start ..< nameStart]: return
  let sizes = url[start + Fill.len ..< nameStart].split(',')
  if sizes.len < 2 or not sizes[1].startsWith("h_"): return
  try:
    let (w, h) = (parseInt(sizes[0]), parseInt(sizes[1][2 .. ^1]))
    if w > 0 and h > 0: result = url[0 ..< start] & "/v1/fill/w_1200,h_" & $(1200 * h div w) & ",al_c,q_85" & url[nameStart .. ^1]
  except ValueError: discard

proc imageKey(url: string): string =
  ## One picture in several sizes: the query (`?width=1200` / `?w=800`) and a size suffix in the file name
  ## (`-1152x648`) are not part of its identity -- but only for a path that names an image file; other addresses
  ## (`img.php?id=7`) stay whole. A Wix picture is its media id, whatever the transform.
  let wix = wixMedia(url)
  if wix.len > 0: return wix
  let cut = url.find({'?', '#'})
  let path = if cut < 0: url else: url[0 ..< cut]
  let lower = path.toLowerAscii()
  for ext in [".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif"]:
    if lower.endsWith(ext):
      return withoutSizeSuffix(path[0 ..< path.len - ext.len]) & ext
  url

proc addImage(into: var seq[string], url: string) =
  if url.len == 0: return
  for known in into:
    if imageKey(known) == imageKey(url): return
  into.add url

proc addImgTags(html, lower, baseUrl: string, into: var seq[string]) =
  ## `<img>` sources in document order (lazy-loading `data-src` when `src` is a placeholder), 1-pixel trackers skipped.
  var at = 0
  while into.len < MaxImages:
    let start = tagStart(lower, "img", at)
    if start < 0: return
    let stop = max(lower.find('>', start), start)
    let tag = html[start .. stop]
    let lowerTag = lower[start .. stop]
    at = stop + 1
    if attrValue(tag, lowerTag, "width") in ["0", "1"] or attrValue(tag, lowerTag, "height") in ["0", "1"]: continue
    var url = absoluteImage(baseUrl, attrValue(tag, lowerTag, "src"))
    if url.len == 0: url = absoluteImage(baseUrl, attrValue(tag, lowerTag, "data-src"))
    into.addImage wixSharp(url)

proc keepFigureImages(html, lower: var string) =
  ## A `<figure>` is dropped like the other non-text parts, but its pictures stay in place (the caption goes).
  var at = 0
  while true:
    let start = tagStart(lower, "figure", at)
    if start < 0: return
    let stop = elementEnd(lower, "figure", start)
    var imgs = ""
    var p = start
    while true:
      let img = tagStart(lower, "img", p)
      if img < 0 or img >= stop: break
      let gt = lower.find('>', img)
      if gt < 0 or gt >= stop: break
      imgs.add html[img .. gt]
      p = gt + 1
    html[start ..< stop] = imgs
    lower[start ..< stop] = imgs.toLowerAscii()
    at = start + imgs.len

type PartState = object
  ## what extractPart has collected while it walks one page part
  found: seq[string]        # the absolute address of each LinkOn of the paragraphs, in order
  paragraphs: seq[string]
  textChars: int
  placed: seq[string]       # the wanted images already put in
  blockStart: int
  # the block structure as plain text: list items get "1. " / Bullet, quoted paragraphs QuoteMark, <hr> a Rule
  lists: seq[int]           # open lists, innermost last: the next number of an <ol>, -1 for a <ul>
  quotes: int               # open <blockquote>s
  itemMark: string          # the mark of an <li> just opened, for its first text (which may sit in a <p> inside it)
  blockOpen: string         # the tag that opened the current block ("" after a closing tag)

proc addTextBlock(st: var PartState, chunk, lowerChunk, pageUrl: string) =
  ## the text of one block as a paragraph, unless it is a link list
  var chunkLinks: seq[string]
  var text = sanitizeToPlainText(markStyles(chunk, lowerChunk, chunkLinks))
  if text.strip().startsWith("| "): text = text.strip()[2 .. ^1]   # first cell of a table row
  # a heading may be all link ("5. <a>Plugin name</a>"); only body text with too many links is a link list
  if plainText(text).len > 0 and (st.blockOpen in Headings or linkTextLen(chunk, lowerChunk) * 10 <= text.len * 6):
    st.paragraphs.add (if st.quotes > 0: QuoteMark else: "") & st.itemMark & (if st.blockOpen in Headings: $HeadingMark else: "") & text
    st.itemMark = ""
    st.textChars += text.len
    for href in chunkLinks: st.found.add absoluteLink(pageUrl, href)

proc placeImages(st: var PartState, chunk, lowerChunk, pageUrl: string, images: seq[string]) =
  var imgFound: seq[string]
  addImgTags(chunk, lowerChunk, pageUrl, imgFound)
  for url in imgFound:
    for wanted in images:
      if imageKey(wanted) == imageKey(url) and wanted notin st.placed:
        st.placed.add wanted
        st.paragraphs.add ImageMarker & wanted

proc trackList(st: var PartState, ordered, closing: bool) =
  if not closing: st.lists.add(if ordered: 1 else: -1)
  elif st.lists.len > 0: st.lists.setLen(st.lists.len - 1)

proc nextItemMark(st: var PartState): string =
  ## the mark of an <li> that opens now; counts on in an ordered list
  result = repeat("  ", max(0, st.lists.len - 1))   # nested lists are indented
  if st.lists.len == 0 or st.lists[^1] <= 0: return result & Bullet
  result.add $st.lists[^1] & ". "
  inc st.lists[^1]

proc trackStructure(st: var PartState, tag: string, closing: bool) =
  ## lists, list items, quotes and rules change how the following paragraphs are marked
  case tag
  of "ol", "ul": st.trackList(tag == "ol", closing)
  of "li": st.itemMark = if closing: "" else: st.nextItemMark()   # an item without text: its mark does not go to the next paragraph
  of "blockquote": st.quotes = max(0, st.quotes + (if closing: -1 else: 1))
  of "hr":
    if st.paragraphs.len > 0 and st.paragraphs[^1] != Rule: st.paragraphs.add Rule   # two in a row (the text between was dropped) are one
  else: discard

proc takePre(st: var PartState, part, lower: string, at: int): int =
  ## the whole <pre> element as one paragraph, with its spaces and lines; returns where the walk goes on
  let stop = elementEnd(lower, "pre", at)
  let gt = part.find('>', at)
  let inner = part[(if gt < 0 or gt >= stop: stop else: gt + 1) ..< stop]
  var lines = htmlToText(inner).replace("\r", "").replace("\t", "    ").split('\n')
  for line in lines.mitems: line = line.strip(leading = false)
  while lines.len > 0 and lines[0].strip().len == 0: lines.delete(0)
  while lines.len > 0 and lines[^1].strip().len == 0: lines.setLen(lines.len - 1)
  if lines.len > 0:
    var pre = ""
    for line in lines: pre.add PreMark & line.replace(PreMark, ' ')
    st.paragraphs.add pre
    for line in lines: st.textChars += line.len
  st.blockStart = stop
  st.blockOpen = ""
  stop

const
  ImageNoise = ["script", "noscript", "template", "nav", "aside", "footer", "form", "iframe"]
  NoiseWords = ["author", "authors", "bio", "avatar", "byline", "related", "share", "sharing", "social", "comment",
                "comments", "newsletter", "promo", "recommended", "teaser", "teasers", "ad", "ads", "advert", "sponsored",
                "audio", "player", "divider"]   # a blog's audio player and the "|" between its date and share links
  NoiseBlocks = ["div", "section", "ul", "ol", "header", "figure", "span"]

proc isNoise(value: string): bool =
  ## A class or id that names a side part: "author-mini-bio", "ad-wrapper", "related_stories" (whole words only,
  ## so "header" or "loading" do not count).
  for token in value.toLowerAscii().splitWhitespace():
    for word in token.split({'-', '_'}):
      if word in NoiseWords: return true

proc dropNoise(html, lower: var string) =
  ## Removes the article's side parts: navigation, asides, footers, forms, and blocks whose class / id names an author
  ## box, sharing, related stories, comments, newsletters or ads.
  dropElements(html, lower, ImageNoise)
  var at = 0
  while true:
    at = lower.find('<', at)
    if at < 0: return
    let nameEnd = tagNameEnd(lower, at + 1)
    let name = lower[at + 1 ..< nameEnd]
    if name in NoiseBlocks:
      let gt = lower.find('>', at)
      if gt < 0: return
      let tag = html[at .. gt]
      let lowerTag = lower[at .. gt]
      if at > 0 and (isNoise(attrValue(tag, lowerTag, "class")) or isNoise(attrValue(tag, lowerTag, "id"))):
        let stop = elementEnd(lower, name, at)
        html.delete(at ..< stop); lower.delete(at ..< stop)
        continue
    at = nameEnd

proc nextBlockTag(lower: string, start: int): tuple[at: int, name: string, closing: bool] =
  ## The first block-level tag at or after `start`; at = lower.len and no name if there is none.
  var at = lower.find('<', start)
  while at >= 0:
    let closing = at + 1 < lower.len and lower[at + 1] == '/'
    let nameStart = if closing: at + 2 else: at + 1
    let name = lower[nameStart ..< tagNameEnd(lower, nameStart)]
    if name in BlockTags: return (at, name, closing)
    at = lower.find('<', at + 1)
  (lower.len, "", false)

proc extractPart(part, lower: var string, pageUrl: string, images: seq[string], links: var seq[string]): string =
  ## Paragraphs of one page part; "" when less than MinChars are found. `links`: the absolute address ("" = unusable)
  ## of each LinkOn of the paragraphs, in order; untouched when "" is returned.
  keepFigureImages(part, lower)
  dropElements(part, lower, Dropped)
  dropNoise(part, lower)   # the root keeps itself: GitHub's "comment-body markdown-body"
  # cut into blocks at every block-level tag, then keep the blocks that are text rather than link lists
  var st = PartState()
  var searchFrom = 0
  while true:
    let (at, tag, closing) = nextBlockTag(lower, searchFrom)
    let chunk = part[st.blockStart ..< at]
    let lowerChunk = lower[st.blockStart ..< at]
    st.addTextBlock(chunk, lowerChunk, pageUrl)
    if images.len > 0: st.placeImages(chunk, lowerChunk, pageUrl, images)
    if at == part.len: break
    if tag == "pre" and not closing:
      searchFrom = st.takePre(part, lower, at)
      continue
    st.trackStructure(tag, closing)
    st.blockOpen = if closing: "" else: tag
    st.blockStart = at
    searchFrom = at + 1
  if st.textChars < MinChars: return ""
  while st.paragraphs.len > 0 and st.paragraphs[^1].startsWith(HeadingMark) and LinkOn notin st.paragraphs[^1]:
    st.paragraphs.setLen(st.paragraphs.len - 1)   # a heading whose section was all footnotes / boxes
  links.add st.found
  st.paragraphs.join("\n\n")

const
  WikiNoise = ["noprint", "metadata", "mw-editsection", "navbox", "navbox-styles", "reference", "mw-references-wrap",
               "references", "reflist", "catlinks", "infobox", "mw-empty-elt", "navigation-not-searchable"]
  VoidTags = ["img", "br", "hr", "link", "meta", "input", "source", "wbr", "area", "col", "embed", "track", "param"]

proc isWikiNoise(tag, lowerTag: string): bool =
  for word in attrValue(tag, lowerTag, "class").toLowerAscii().splitWhitespace():
    if word in WikiNoise: return true

proc dropWikiNoise*(html: string): string =
  ## A Wikipedia page without what its print view hides or a reader does not need: "From Wikipedia…", hatnotes and
  ## [edit] links (noprint / mw-editsection), navigation boxes, footnote marks and lists, infoboxes, authority and
  ## person data (metadata). Elements whose class holds one of WikiNoise as a whole word are left out.
  let lower = html.toLowerAscii()
  result = newStringOfCap(html.len)
  var copied = 0
  var at = 0
  while true:
    at = lower.find('<', at)
    if at < 0: break
    let nameEnd = tagNameEnd(lower, at + 1)
    let name = lower[at + 1 ..< nameEnd]
    let gt = lower.find('>', nameEnd)
    if name.len == 0 or gt < 0 or name in VoidTags or lower[gt - 1] == '/':
      at = nameEnd; continue
    if isWikiNoise(html[at .. gt], lower[at .. gt]):
      result.add html[copied ..< at]
      copied = elementEnd(lower, name, at)
      at = copied
    else: at = gt + 1
  result.add html[copied .. ^1]

proc extractText*(body, contentType, pageUrl: string, images: seq[string], links: var seq[string]): string =
  ## Paragraphs of the main content separated by blank lines; "" when less than MinChars are found. Each picture of
  ## `images` (pageImages) gets a paragraph `ImageMarker & url` where it stands in the article, once. `links`: the
  ## address of each link mark (LinkOn) in the text, in order, "" for a link that cannot be opened (mailto:, javascript:).
  ## The <article> with the most text is used. With several <article>s and none of them long enough (a list of
  ## cards) the page's <main>, then <body>, are tried; a single short <article> is a stub or a JavaScript page.
  var html = escapeAttrBrackets(transcodeToUtf8(body, pageCharset(contentType, body)))
  if "mw-parser-output" in html: html = dropWikiNoise(html)
  let lowerAll = html.toLowerAscii()
  var (part, lower) = byClass(html, lowerAll, "markdown-body")
  if part.len > 0:
    result = extractPart(part, lower, pageUrl, images, links)
    if result.len > 0: return
  var articles: int
  (part, lower, articles) = bestInner(html, lowerAll, "article")
  if articles > 0:
    result = extractPart(part, lower, pageUrl, images, links)
    if result.len > 0 or articles == 1: return
  (part, lower) = inner(html, lowerAll, "main")
  if part.len > 0:
    result = extractPart(part, lower, pageUrl, images, links)
    if result.len > 0 or articles == 0: return
  (part, lower) = inner(html, lowerAll, "body")
  if part.len == 0: (part, lower) = (html, lowerAll)
  result = extractPart(part, lower, pageUrl, images, links)

proc extractText*(body, contentType: string, pageUrl = "", images: seq[string] = @[]): string =
  ## extractText without the links.
  var links: seq[string]
  extractText(body, contentType, pageUrl, images, links)

proc pageImages*(body, pageUrl: string): seq[string] =
  ## The pictures of the article itself: the `<img>` of `<article>` (else `<main>`) without its side parts (author box,
  ## sharing, related stories, ads, see dropNoise). The rest of the page and its share image (og:image) are left out.
  let lowerAll = body.toLowerAscii()
  var (part, lower, _) = bestInner(body, lowerAll, "article")
  if part.len == 0: (part, lower) = inner(body, lowerAll, "main")
  dropNoise(part, lower)
  addImgTags(part, lower, pageUrl, result)

proc ensureCache*(db: PDb) =
  ## The cache table: one row per story that was fetched, text "" = nothing readable found (no second try);
  ## article_images = the article's picture addresses, one per line, NULL = not collected yet (the page is loaded again).
  db.exec("""CREATE TABLE IF NOT EXISTS fulltext (
    story_id INTEGER PRIMARY KEY REFERENCES story(id) ON DELETE CASCADE, text TEXT NOT NULL, article_images TEXT)""")
  let columns = db.prepare("SELECT 1 FROM pragma_table_info('fulltext') WHERE name = 'article_images'")
  defer: finalize(columns)
  if not columns.step(): db.exec("ALTER TABLE fulltext ADD COLUMN article_images TEXT")   # caches from before: NULL
  let linkColumn = db.prepare("SELECT 1 FROM pragma_table_info('fulltext') WHERE name = 'article_links'")
  defer: finalize(linkColumn)
  if not linkColumn.step(): db.exec("ALTER TABLE fulltext ADD COLUMN article_links TEXT")   # the address of each link mark, one per line
  # the share image (og:image) of a story's page, from its first bytes: a thumbnail without the whole page ("" = none)
  db.exec("""CREATE TABLE IF NOT EXISTS share_image (
    story_id INTEGER PRIMARY KEY REFERENCES story(id) ON DELETE CASCADE, url TEXT NOT NULL)""")

proc cachedText*(db: PDb, storyId: int64): tuple[found: bool, text: string] =
  let st = db.prepare("SELECT text FROM fulltext WHERE story_id = ?1")
  defer: finalize(st)
  st.bindInt(1, storyId)
  if st.step(): (true, st.colText(0)) else: (false, "")

proc forgetText*(db: PDb, storyId: int64) =
  ## Drops a story's cached page (text, pictures, links): it is loaded again when shown.
  let st = db.prepare("DELETE FROM fulltext WHERE story_id = ?1")
  defer: finalize(st)
  st.bindInt(1, storyId)
  discard st.step()

proc cachedImages*(db: PDb, storyId: int64): tuple[known: bool, urls: seq[string]] =
  ## known = false: the page was not loaded since pictures are collected.
  let st = db.prepare("SELECT article_images IS NOT NULL, coalesce(article_images, '') FROM fulltext WHERE story_id = ?1")
  defer: finalize(st)
  st.bindInt(1, storyId)
  if st.step() and st.colInt(0) == 1:
    result.known = true
    for line in st.colText(1).splitLines(): result.urls.addImage line

proc cachedLinks*(db: PDb, storyId: int64): seq[string] =
  ## The address of each link mark of the cached text, in order ("" = none); empty for a cache without links.
  let st = db.prepare("SELECT coalesce(article_links, '') FROM fulltext WHERE story_id = ?1")
  defer: finalize(st)
  st.bindInt(1, storyId)
  if st.step():
    let joined = st.colText(0)
    if joined.len > 0: result = joined.split('\n')

proc cachedShareImage*(db: PDb, storyId: int64): tuple[known: bool, url: string] =
  let st = db.prepare("SELECT url FROM share_image WHERE story_id = ?1")
  defer: finalize(st)
  st.bindInt(1, storyId)
  if st.step(): (true, st.colText(0)) else: (false, "")

proc storeShareImage*(db: PDb, storyId: int64, url: string) =
  let st = db.prepare("INSERT OR REPLACE INTO share_image (story_id, url) SELECT ?1, ?2 WHERE EXISTS (SELECT 1 FROM story WHERE id = ?1)")
  defer: finalize(st)
  st.bindInt(1, storyId); st.bindText(2, url)
  discard st.step()

proc storeText*(db: PDb, storyId: int64, text: string, images: seq[string] = @[], links: seq[string] = @[]) =
  let st = db.prepare("""INSERT OR REPLACE INTO fulltext (story_id, text, article_images, article_links) SELECT ?1, ?2, ?3, ?4
    WHERE EXISTS (SELECT 1 FROM story WHERE id = ?1)""")
  defer: finalize(st)
  st.bindInt(1, storyId); st.bindText(2, text); st.bindText(3, images.join("\n")); st.bindText(4, links.join("\n"))
  discard st.step()
