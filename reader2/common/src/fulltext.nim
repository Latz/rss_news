## Full text of an article page: the readable paragraphs without navigation, boilerplate and scripts
## (a small Readability-like extractor), and its cache in the reader database.
import std/strutils
import feedcore/[charset, htmlsanitize]
import store

const
  MinChars* = 200   # less than this is a teaser or a JavaScript page: the feed text is shown instead
  Dropped = ["script", "style", "noscript", "template", "svg", "nav", "header", "footer", "aside", "form", "button",
             "figure", "select", "iframe"]
  BlockTags = ["p", "div", "li", "br", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "tr", "section", "ul", "ol"]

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

proc dropElements(html, lower: var string) =
  for name in Dropped:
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

proc extractText*(body, contentType: string): string =
  ## Paragraphs of the main content separated by blank lines; "" when less than MinChars are found.
  let html = transcodeToUtf8(body, pageCharset(contentType, body))
  let lowerAll = html.toLowerAscii()
  var (part, lower) = inner(html, lowerAll, "article")
  if part.len == 0: (part, lower) = inner(html, lowerAll, "main")
  if part.len == 0: (part, lower) = inner(html, lowerAll, "body")
  if part.len == 0: (part, lower) = (html, lowerAll)
  dropElements(part, lower)
  # cut into blocks at every block-level tag, then keep the blocks that are text rather than link lists
  var paragraphs: seq[string]
  var blockStart = 0
  var at = 0
  while at <= part.len:
    var isBreak = at == part.len
    if not isBreak and part[at] == '<':
      var nameStart = at + 1
      if nameStart < part.len and part[nameStart] == '/': inc nameStart
      var nameEnd = nameStart
      while nameEnd < part.len and lower[nameEnd] in {'a'..'z', '0'..'9'}: inc nameEnd
      isBreak = lower[nameStart ..< nameEnd] in BlockTags
    if isBreak:
      let chunk = part[blockStart ..< at]
      let text = sanitizeToPlainText(chunk)
      if text.len > 0 and linkTextLen(chunk, lower[blockStart ..< at]) * 10 <= text.len * 6:   # at most 60 % link text
        paragraphs.add text
      blockStart = at
    inc at
  result = paragraphs.join("\n\n")
  if result.len < MinChars: result = ""

proc ensureCache*(db: PDb) =
  ## The cache table: one row per story that was fetched, text "" = nothing readable found (no second try).
  db.exec("""CREATE TABLE IF NOT EXISTS fulltext (
    story_id INTEGER PRIMARY KEY REFERENCES story(id) ON DELETE CASCADE, text TEXT NOT NULL)""")

proc cachedText*(db: PDb, storyId: int64): tuple[found: bool, text: string] =
  let st = db.prepare("SELECT text FROM fulltext WHERE story_id = ?1")
  defer: finalize(st)
  st.bindInt(1, storyId)
  if st.step(): (true, st.colText(0)) else: (false, "")

proc storeText*(db: PDb, storyId: int64, text: string) =
  let st = db.prepare("INSERT OR REPLACE INTO fulltext (story_id, text) SELECT ?1, ?2 WHERE EXISTS (SELECT 1 FROM story WHERE id = ?1)")
  defer: finalize(st)
  st.bindInt(1, storyId); st.bindText(2, text)
  discard st.step()
