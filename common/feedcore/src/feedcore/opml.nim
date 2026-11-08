## OPML import and export, shared by every program with a feed list. The scanner is deliberately not an XML parser:
## NewsBlur's exports are not well-formed (declared encoding 'utf8'), and all that matters is the nesting of <outline>
## tags. Folders nest to any depth.
import std/[strutils, unicode]
import ./[types, feedrules]

type
  OpmlEntry* = object
    folders*: seq[string]   ## path from the root; empty = top level
    title*, url*: string    ## url "" = an (empty) folder entry: `folders` is its full path, the last element its name

proc decodeEntities(text: string): string =
  if '&' notin text: return text
  var pos = 0
  while pos < text.len:
    if text[pos] == '&':
      let semi = text.find(';', pos, min(text.high, pos + 10))
      if semi > pos:
        let name = text[pos + 1 ..< semi]
        var replacement = ""
        case name
        of "amp": replacement = "&"
        of "lt": replacement = "<"
        of "gt": replacement = ">"
        of "quot": replacement = "\""
        of "apos": replacement = "'"
        else:
          var code = -1
          if name.startsWith("#x") or name.startsWith("#X"):
            try: code = parseHexInt(name[2 .. ^1]) except ValueError: discard
          elif name.startsWith("#"):
            try: code = parseInt(name[1 .. ^1]) except ValueError: discard
          if code > 0 and code <= 0x10FFFF:
            replacement = ""
            if code < 0x80: replacement.add char(code)
            elif code < 0x800: replacement.add char(0xC0 or (code shr 6)); replacement.add char(0x80 or (code and 0x3F))
            elif code < 0x10000:
              replacement.add char(0xE0 or (code shr 12)); replacement.add char(0x80 or ((code shr 6) and 0x3F)); replacement.add char(0x80 or (code and 0x3F))
            else:
              replacement.add char(0xF0 or (code shr 18)); replacement.add char(0x80 or ((code shr 12) and 0x3F))
              replacement.add char(0x80 or ((code shr 6) and 0x3F)); replacement.add char(0x80 or (code and 0x3F))
        if replacement.len > 0:
          result.add replacement; pos = semi + 1; continue
    result.add text[pos]; inc pos

proc attrOf(tag, name: string): string =
  ## Value of attribute `name` in the tag text (quotes " or '), "" if absent. Names match whole words only.
  var pos = 0
  while true:
    pos = tag.find(name, pos)
    if pos < 0: return
    let before = if pos > 0: tag[pos - 1] else: ' '
    var after = pos + name.len
    while after < tag.len and tag[after] in {' ', '\t', '\r', '\n'}: inc after
    if before in {' ', '\t', '\r', '\n', '"', '\''} and after < tag.len and tag[after] == '=':
      inc after
      while after < tag.len and tag[after] in {' ', '\t', '\r', '\n'}: inc after
      if after < tag.len and tag[after] in {'"', '\''}:
        let quote = tag[after]
        let close = tag.find(quote, after + 1)
        return decodeEntities(tag[after + 1 ..< (if close < 0: tag.len else: close)])
      return
    pos += name.len

proc parseOpml*(raw: string): seq[OpmlEntry] =
  ## One entry per <outline> with an xmlUrl (http/https only), in document order, plus one per empty folder.
  var stack: seq[string]      # names of the open folders
  var hasContent: seq[bool]   # whether the folder at the same stack level has produced an entry
  var pos = 0
  while true:
    let open = raw.find('<', pos)
    if open < 0: break
    if raw.continuesWith("<!--", open):                       # a comment may hold anything, also '>'
      let endComment = raw.find("-->", open + 4)
      pos = if endComment < 0: raw.len else: endComment + 3
      continue
    let close = raw.find('>', open)
    if close < 0: break
    pos = close + 1
    let tag = raw[open + 1 ..< close]
    if tag.startsWith("/outline"):
      if stack.len > 0:
        if not hasContent[^1]: result.add OpmlEntry(folders: stack)
        stack.setLen(stack.len - 1); hasContent.setLen(hasContent.len - 1)
    elif tag.startsWith("outline") and (tag.len == 7 or tag[7] in {' ', '\t', '\r', '\n', '/'}):   # also a bare <outline>: its </outline> must pair up
      let selfClosing = tag.endsWith("/")
      let url = attrOf(tag, "xmlUrl").strip()
      var name = attrOf(tag, "text").strip()
      if name.len == 0: name = attrOf(tag, "title").strip()
      if url.len > 0:
        if httpLinkOnly(url).len > 0:
          result.add OpmlEntry(folders: stack, title: name, url: url)
          for i in 0 ..< hasContent.len: hasContent[i] = true
      elif not selfClosing:
        stack.add(if name.len > 0: name else: "?"); hasContent.add false
      elif name.len > 0:
        result.add OpmlEntry(folders: stack & name)           # an empty folder written as <outline .../>

proc normalizeUtf8*(raw: string): string =
  ## Valid UTF-8 as is; otherwise the bytes are taken as Latin-1.
  if raw.validateUtf8() < 0: return raw
  for ch in raw:
    if ch.byte < 0x80: result.add ch
    else: result.add char(0xC0 or (ch.byte shr 6)); result.add char(0x80 or (ch.byte and 0x3F))

proc opmlFeedRows*(raw: string): seq[FeedRow] =
  ## The feeds of an OPML file as feed list rows (enabled); the folder path becomes the category ("Tech/News").
  for entry in parseOpml(normalizeUtf8(raw)):
    if entry.url.len > 0:
      result.add FeedRow(url: entry.url, name: entry.title, category: entry.folders.join("/"), enabled: true)

proc xmlEscape(text: string): string =
  for ch in text:
    case ch
    of '&': result.add "&amp;"
    of '<': result.add "&lt;"
    of '>': result.add "&gt;"
    of '"': result.add "&quot;"
    of '\n', '\r', '\t': result.add ' '
    else: result.add ch

proc toOpml*(rows: openArray[FeedRow], title = "Feeds"): string =
  ## OPML 2.0; a category becomes one folder outline (opmlFeedRows reads it back unchanged), in first-seen order.
  proc feedLine(row: FeedRow, indent: string): string =
    let name = xmlEscape(if row.name.len > 0: row.name else: row.url)
    indent & "<outline type=\"rss\" text=\"" & name & "\" title=\"" & name & "\" xmlUrl=\"" & xmlEscape(row.url) & "\"/>\n"
  result = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\">\n  <head><title>" & xmlEscape(title) &
           "</title></head>\n  <body>\n"
  var categories: seq[string]
  for row in rows:
    if row.category.len == 0: result.add feedLine(row, "    ")
    elif row.category notin categories: categories.add row.category
  for category in categories:
    result.add "    <outline text=\"" & xmlEscape(category) & "\" title=\"" & xmlEscape(category) & "\">\n"
    for row in rows:
      if row.category == category: result.add feedLine(row, "      ")
    result.add "    </outline>\n"
  result.add "  </body>\n</opml>\n"
