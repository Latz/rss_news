## Fast tree builder for well-formed feed bodies, producing the same XmlNode tree as
## std/xmlparser (minus one thing: adjacent text pieces, e.g. "a &amp; b", come out as one
## text node instead of several; every reader here concatenates them anyway).
##
## The stdlib parser appends token text one character at a time, and a body with escaped
## HTML (&lt;p&gt;...) turns into thousands of tiny nodes. This one scans the string by
## index, copies text in slices and merges adjacent text.
##
## It only handles documents the stdlib parser would accept without a single error.
## Anything else (malformed markup, NUL bytes, unquoted attributes, bare ampersands, ...)
## makes `parseXmlFast` return nil so the caller can run the stdlib parser, which keeps
## the exact error messages and its leniency for the rest.

import std/[xmltree, strtabs, strutils, unicode]

const
  NameStart = {'A'..'Z', 'a'..'z', '_', ':', '\128'..'\255'}
  NameCh = NameStart + {'0'..'9', '.', '-'}
  Ws = {' ', '\t', '\r', '\n'}
  MaxDepth = 400

type EntKind = enum ekError, ekChars, ekNamed

proc skipWs(s: string, i: var int) {.inline.} =
  while i < s.len and s[i] in Ws: inc i

proc scanName(s: string, i: var int): string =
  ## "" when no name starts at i
  let n = s.len
  var j = i
  if j >= n or s[j] notin NameStart: return ""
  inc j
  while j < n and s[j] in NameCh: inc j
  result = s[i ..< j]
  i = j

proc findEnd(s: string, c: char, c2: char, c3: char, start: int): int =
  ## index of the first c c2 c3 (c2 and c3 may repeat c) at or after start, -1 if none; a
  ## memchr hop per candidate, strutils.find(string) would build a skip table on every call
  var k = start
  while true:
    k = s.find(c, k)
    if k < 0 or k + 2 >= s.len: return -1
    if s[k + 1] == c2 and s[k + 2] == c3: return k
    inc k

proc findPiEnd(s: string, start: int): int =
  var k = start
  while true:
    k = s.find('?', k)
    if k < 0 or k + 1 >= s.len: return -1
    if s[k + 1] == '>': return k
    inc k

proc addNorm(dest: var string, s: string, a, b: int) =
  ## appends s[a ..< b], CR LF and lone CR becoming LF
  if b <= a: return
  if s.find('\r', a, b - 1) < 0:
    let at = dest.len
    dest.setLen(at + b - a)
    copyMem(addr dest[at], unsafeAddr s[a], b - a)
    return
  var k = a
  while k < b:
    let c = s[k]
    if c == '\r':
      dest.add '\n'
      if k + 1 < b and s[k + 1] == '\n': inc k
    else:
      dest.add c
    inc k

proc norm(s: string, a, b: int): string =
  if b <= a: return ""
  if s.find('\r', a, b - 1) < 0: return s[a ..< b]
  result = newStringOfCap(b - a)
  addNorm(result, s, a, b)

proc parseEntity(s: string, i: var int, dest: var string): EntKind =
  ## s[i] == '&'. Mirrors parsexml.parseEntity; for ekNamed `dest` only gets the name.
  let n = s.len
  template c(k: int): char = (if k < n: s[k] else: '\0')
  var p = i + 1
  result = ekChars
  if c(p) == '#':
    inc p
    var r = 0
    var digits = 0
    if c(p) == 'x':
      inc p
      while true:
        let d = c(p)
        case d
        of '0'..'9': r = (r shl 4) or (ord(d) - ord('0'))
        of 'a'..'f': r = (r shl 4) or (ord(d) - ord('a') + 10)
        of 'A'..'F': r = (r shl 4) or (ord(d) - ord('A') + 10)
        else: break
        inc p
        inc digits
    else:
      while c(p) in {'0'..'9'}:
        r = r * 10 + (ord(c(p)) - ord('0'))
        inc p
        inc digits
    if digits == 0 or digits > 8: return ekError
    dest.add toUTF8(Rune(r))
  elif c(p) == 'l' and c(p + 1) == 't' and c(p + 2) == ';':
    dest.add '<'
    inc p, 2
  elif c(p) == 'g' and c(p + 1) == 't' and c(p + 2) == ';':
    dest.add '>'
    inc p, 2
  elif c(p) == 'a' and c(p + 1) == 'm' and c(p + 2) == 'p' and c(p + 3) == ';':
    dest.add '&'
    inc p, 3
  elif c(p) == 'a' and c(p + 1) == 'p' and c(p + 2) == 'o' and c(p + 3) == 's' and c(p + 4) == ';':
    dest.add '\''
    inc p, 4
  elif c(p) == 'q' and c(p + 1) == 'u' and c(p + 2) == 'o' and c(p + 3) == 't' and c(p + 4) == ';':
    dest.add '"'
    inc p, 4
  else:
    let name = scanName(s, p)
    if name.len == 0: return ekError
    if c(p) == ';':
      result = ekNamed
    else:
      dest.add '&'
    dest.add name
  if c(p) == ';': inc p
  i = p

proc parseAttrValue(s: string, i: var int, quote: char, value: var string): bool =
  ## s[i] is the first character after the opening quote. Same value rules as the stdlib:
  ## runs of white space collapse to one space and are dropped at both ends.
  let n = s.len
  var j = i
  var simple = true
  var prev = '\0'
  while j < n and s[j] != quote:
    let c = s[j]
    if c == '&' or c == '\t' or c == '\r' or c == '\n' or (c == ' ' and (prev == ' ' or j == i)) or (c == '/' and prev == ' '):
      simple = false
      break
    prev = c
    inc j
  if simple:
    if j >= n: return false
    if prev == ' ': simple = false
    else:
      value = s[i ..< j]
      i = j + 1
      return true
  var pendingSpace = false
  j = i
  while true:
    if j >= n: return false
    let c = s[j]
    case c
    of '&':
      if pendingSpace:
        value.add ' '
        pendingSpace = false
      if parseEntity(s, j, value) == ekError: return false
    of ' ', '\t', '\r', '\n':
      pendingSpace = true
      inc j
    of '/':
      # parsexml adds a '/' without first writing out a pending space ("a /b" -> "a/ b")
      value.add c
      inc j
    else:
      if c == quote:
        inc j
        break
      if pendingSpace:
        value.add ' '
        pendingSpace = false
      value.add c
      inc j
  i = j
  result = true

proc parseXmlFast*(s: string): XmlNode =
  ## nil: the caller has to use the stdlib parser for this document
  let n = s.len
  if n == 0 or '\0' in s: return nil
  template ch(k: int): char = (if k < n: s[k] else: '\0')

  var i = 0
  var root: XmlNode = nil
  var stack: seq[XmlNode] = @[]
  var text = ""               # text collected since the last non-text token
  var nextLt = -1
  var keepWs = false          # last token was text, an entity or a comment: white space after it is kept

  template flushText =
    if text.len > 0:
      stack[^1].add newText(move text)
      text = ""

  # prolog: white space, comments, processing instructions, doctype, then the root start tag
  block prolog:
    while true:
      let c = ch(i)
      if c in Ws: inc i
      elif c == '<':
        let d = ch(i + 1)
        if d == '?':
          let e = findPiEnd(s, i + 2)
          if e < 0: return nil
          if ch(i + 2) notin NameStart: return nil
          i = e + 2
        elif d == '!':
          if ch(i + 2) == '-' and ch(i + 3) == '-':
            let e = findEnd(s, '-', '-', '>', i + 4)
            if e < 0: return nil
            i = e + 3
          elif s.continuesWith("[CDATA[", i + 2): return nil
          else:
            var open = 0
            var j = i + 2
            while true:
              if j >= n: return nil
              let x = s[j]
              if x == '<': inc open
              elif x == '>':
                if open <= 0: break
                dec open
              inc j
            i = j + 1
        elif d == '/': return nil
        else: break prolog
      else: return nil

  while true:
    let c = ch(i)
    case c
    of '<':
      let d = ch(i + 1)
      if d == '/':
        flushText()
        inc i, 2
        let name = scanName(s, i)
        if name.len == 0 or stack.len == 0 or name != stack[^1].tag: return nil
        skipWs(s, i)
        if ch(i) != '>': return nil
        inc i
        discard stack.pop()
        if stack.len == 0: return root
        keepWs = false
      elif d == '!':
        if s.continuesWith("[CDATA[", i + 2):
          if stack.len == 0: return nil
          flushText()
          let e = findEnd(s, ']', ']', '>', i + 9)
          if e < 0: return nil
          stack[^1].add newCData(norm(s, i + 9, e))
          i = e + 3
          keepWs = false
        elif ch(i + 2) == '-' and ch(i + 3) == '-':
          flushText()
          let e = findEnd(s, '-', '-', '>', i + 4)
          if e < 0: return nil
          stack[^1].add newComment(norm(s, i + 4, e))
          i = e + 3
          keepWs = true
        else:
          flushText()
          var open = 0
          var j = i + 2
          while true:
            if j >= n: return nil
            let x = s[j]
            if x == '<': inc open
            elif x == '>':
              if open <= 0: break
              dec open
            inc j
          i = j + 1
          keepWs = false
      elif d == '?':
        flushText()
        inc i, 2
        if scanName(s, i).len == 0: return nil
        let e = findPiEnd(s, i)
        if e < 0: return nil
        i = e + 2
        keepWs = false
      else:
        # start tag
        if stack.len > 0: flushText()
        inc i
        let name = scanName(s, i)
        if name.len == 0: return nil
        let node = newElement(name)
        skipWs(s, i)
        var empty = false
        if ch(i) in NameStart:
          let attrs = newStringTable()
          while true:
            let a = ch(i)
            if a == '>':
              inc i
              break
            elif a == '/':
              if ch(i + 1) != '>': return nil
              inc i, 2
              empty = true
              break
            let key = scanName(s, i)
            if key.len == 0: return nil
            skipWs(s, i)
            if ch(i) != '=': return nil
            inc i
            skipWs(s, i)
            let q = ch(i)
            if q != '"' and q != '\'': return nil
            inc i
            var value = ""
            if not parseAttrValue(s, i, q, value): return nil
            attrs[key] = value
            skipWs(s, i)
          node.attrs = attrs
        elif ch(i) == '/':
          if ch(i + 1) != '>': return nil
          inc i, 2
          empty = true
        elif ch(i) == '>':
          inc i
        else:
          return nil
        if stack.len > 0: stack[^1].add node
        else: root = node
        if empty:
          if stack.len == 0: return root
        else:
          if stack.len >= MaxDepth: return nil
          stack.add node
        keepWs = false
    of ' ', '\t', '\r', '\n':
      var j = i + 1
      while j < n and s[j] in Ws: inc j
      if keepWs: addNorm(text, s, i, j)
      i = j
      # a whitespace token, kept or dropped, is never followed by another one; the token that
      # follows decides again
      keepWs = false
    of '&':
      var dest = ""
      case parseEntity(s, i, dest)
      of ekError: return nil
      of ekChars: text.add dest
      of ekNamed:
        flushText()
        stack[^1].add newEntity(dest)
      keepWs = true
    else:
      if i >= n: return nil
      # memchr hops: a byte loop here dominates the whole parse. The next '<' is remembered
      # because text with many entities would otherwise rescan up to it after every one.
      if nextLt <= i:
        nextLt = s.find('<', i + 1)
        if nextLt < 0: nextLt = n
      var j = nextLt
      if nextLt - i > 1:
        let amp = s.find('&', i + 1, nextLt - 1)
        if amp >= 0: j = amp
      addNorm(text, s, i, j)
      i = j
      keepWs = true
