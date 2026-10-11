## Tiny tolerant XML DOM parser, enough for RSS/Atom (real-world feeds are
## often sloppy: unclosed tags, stray ampersands, BOMs).
import std/[strutils, unicode]

type
  Node* = ref object
    name*: string                   ## qualified name, e.g. "content:encoded"
    attrs*: seq[(string, string)]
    text*: string                   ## concatenated direct text/CDATA
    kids*: seq[Node]

proc attr*(n: Node, key: string): string =
  for (k, v) in n.attrs:
    if k == key: return v

proc child*(n: Node, name: string): Node =
  for k in n.kids:
    if k.name == name: return k

proc children*(n: Node, name: string): seq[Node] =
  for k in n.kids:
    if k.name == name: result.add k

proc childText*(n: Node, names: varargs[string]): string =
  for nm in names:
    let c = n.child(nm)
    if c != nil and c.text.strip.len > 0: return c.text.strip

proc decodeEntities*(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i + 1)
      if semi > i and semi - i <= 10:
        let ent = s[i + 1 ..< semi]
        var rep = ""
        case ent
        of "amp": rep = "&"
        of "lt": rep = "<"
        of "gt": rep = ">"
        of "quot": rep = "\""
        of "apos": rep = "'"
        of "nbsp": rep = " "
        of "hellip": rep = "..."
        of "mdash": rep = "-"
        of "ndash": rep = "-"
        else:
          if ent.len > 1 and ent[0] == '#':
            try:
              let cp = if ent[1] in {'x', 'X'}: parseHexInt(ent[2 .. ^1]) else: parseInt(ent[1 .. ^1])
              rep = $Rune(cp)
            except ValueError: discard
        if rep.len > 0:
          result.add rep
          i = semi + 1
          continue
    result.add s[i]
    inc i

proc parseXml*(src: string): Node =
  ## Returns a synthetic root whose kids are the top-level elements.
  result = Node(name: "#root")
  var stack = @[result]
  var i = 0
  if src.startsWith("\xEF\xBB\xBF"): i = 3
  let n = src.len
  while i < n:
    if src[i] != '<':
      let j = src.find('<', i)
      let e = if j < 0: n else: j
      stack[^1].text.add decodeEntities(src[i ..< e])
      i = e
      continue
    if src.continuesWith("<!--", i):
      let e = src.find("-->", i + 4)
      i = if e < 0: n else: e + 3
    elif src.continuesWith("<![CDATA[", i):
      let e = src.find("]]>", i + 9)
      let stop = if e < 0: n else: e
      stack[^1].text.add src[i + 9 ..< stop]
      i = if e < 0: n else: e + 3
    elif src.continuesWith("<?", i) or src.continuesWith("<!", i):
      let e = src.find('>', i)
      i = if e < 0: n else: e + 1
    elif src.continuesWith("</", i):
      let e = src.find('>', i)
      let nm = src[i + 2 ..< (if e < 0: n else: e)].strip
      i = if e < 0: n else: e + 1
      # pop to matching open element (tolerate unclosed children)
      var k = stack.high
      while k > 0 and stack[k].name != nm: dec k
      if k > 0: stack.setLen(k)
    else:
      # start tag
      var j = i + 1
      while j < n and src[j] notin {' ', '\t', '\r', '\L', '>', '/'}: inc j
      let node = Node(name: src[i + 1 ..< j])
      var selfClose = false
      # attributes
      while j < n and src[j] != '>':
        if src[j] in {' ', '\t', '\r', '\L'}: inc j
        elif src[j] == '/': selfClose = true; inc j
        else:
          let ks = j
          while j < n and src[j] notin {'=', ' ', '>', '/', '\t', '\r', '\L'}: inc j
          let key = src[ks ..< j]
          var val = ""
          if j < n and src[j] == '=':
            inc j
            if j < n and src[j] in {'"', '\''}:
              let q = src[j]
              let e = src.find(q, j + 1)
              let stop = if e < 0: n else: e
              val = decodeEntities(src[j + 1 ..< stop])
              j = min(stop + 1, n)
            else:
              let vs = j
              while j < n and src[j] notin {' ', '>', '\t', '\r', '\L'}: inc j
              val = decodeEntities(src[vs ..< j])
          if key.len > 0: node.attrs.add (key, val)
      i = min(j + 1, n)
      stack[^1].kids.add node
      if not selfClose: stack.add node
