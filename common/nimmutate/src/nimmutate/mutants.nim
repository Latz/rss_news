## Finds mutation points in Nim source with a small lexer (not a full parser):
## strings, chars, comments and `backticked` names are skipped, so only real
## operators, keywords and 0/1 literals are touched.
## shortcut: token-level, not AST-level; mutants that do not compile are
## reported as "invalid" by the runner. Upgrade if that noise gets too big.
import std/[strutils, tables]

type Mutant* = object
  file*: string
  pos*, line*, col*: int   # byte offset, 1-based line/col
  orig*, repl*: string
  ctx*: string             # the source line, trimmed

const
  opChars = {'=', '+', '-', '*', '/', '<', '>', '@', '$', '~', '&', '%', '|', '!', '?', '^', '.', ':', '\\'}
  swaps = {
    "==": @["!="], "!=": @["=="],
    "<": @["<=", ">="], ">": @[">=", "<="], "<=": @["<", ">"], ">=": @[">", "<"],
    "+": @["-"], "-": @["+"],
    "and": @["or"], "or": @["and"],
    "true": @["false"], "false": @["true"],
    "not": @[""], "inc": @["dec"], "dec": @["inc"],
    "0": @["1"], "1": @["0"]}.toTable

proc isIdent(c: char): bool = c in IdentChars or c >= '\x80'

proc commentEnd(src: string, i: int): int =
  ## i at '#': the end of a line comment or of a (nested) block comment
  let off = if src.continuesWith("##[", i): 3 elif src.continuesWith("#[", i): 2 else: 0
  var j = i
  if off > 0:
    var depth = 1
    j = i + off
    while j < src.len and depth > 0:
      if src.continuesWith("#[", j):
        inc depth
        j += 2
      elif src.continuesWith("]#", j):
        dec depth
        j += 2
      else: inc j
  else:
    while j < src.len and src[j] != '\n': inc j
  j

proc stringEnd(src: string, i: int): int =
  ## i at '"': the end of a plain, raw or triple-quoted string literal
  var j = i + 1
  if src.continuesWith("\"\"\"", i):
    j = src.find("\"\"\"", i + 3)
    j = if j < 0: src.len else: j + 3
    while j < src.len and src[j] == '"': inc j
  else:
    let raw = i > 0 and src[i-1].isIdent  # r"..." and fmt"..." are raw
    while j < src.len and src[j] != '\n':
      if src[j] == '"':
        if raw and j + 1 < src.len and src[j+1] == '"':
          j += 2
          continue
        inc j
        break
      if src[j] == '\\' and not raw: inc j
      inc j
  j

proc charLiteralEnd(src: string, i: int): int =
  ## i at '\'': just behind the closing quote, or i + 1 when there is none (a type suffix, not a literal)
  var j = i + 1
  if j < src.len and src[j] == '\\': j += 2
  else: inc j
  let lim = min(src.len, i + 10)
  while j < lim and src[j] != '\'': inc j
  if j < lim: j + 1 else: i + 1

proc numberEnd(src: string, i: int): int =
  var j = i
  while j < src.len:
    if src[j].isAlphaNumeric or src[j] == '_': inc j
    elif j + 1 < src.len and ((src[j] == '.' and src[j+1].isDigit) or (src[j] == '\'' and src[j+1].isAlphaNumeric)): j += 2
    else: break
  j

proc scan*(src: string, file = ""): seq[Mutant] =
  var i, ls = 0
  var line = 1
  template jump(b: int) =
    let to = min(b, src.len)
    for k in i ..< to:
      if src[k] == '\n':
        inc line
        ls = k + 1
    i = max(i, to)
  template emit(tok: string, p: int) =
    if tok in swaps:
      var e = src.find('\n', ls)
      if e < 0: e = src.len
      let ctx = src[ls ..< e]
      if "nomutate" notin ctx:
        for r in swaps[tok]:
          result.add Mutant(file: file, pos: p, line: line, col: p - ls + 1, orig: tok, repl: r, ctx: ctx.strip)
  while i < src.len:
    let c = src[i]
    if c == '#': jump commentEnd(src, i)
    elif c == '"': jump stringEnd(src, i)
    elif c == '\'': jump charLiteralEnd(src, i)
    elif c == '`':
      let j = src.find('`', i + 1)
      jump (if j < 0: i + 1 else: j + 1)
    elif c.isDigit:
      let j = numberEnd(src, i)
      emit(src[i ..< j], i)
      jump j
    elif c.isIdent:
      var j = i
      while j < src.len and src[j].isIdent: inc j
      if not (i > 0 and src[i-1] == '.'):  # skip field access like x.not
        emit(src[i ..< j], i)
      jump j
    elif c in opChars:
      var j = i
      while j < src.len and src[j] in opChars: inc j
      emit(src[i ..< j], i)
      jump j
    else:
      jump i + 1

proc apply*(src: string, m: Mutant): string =
  src[0 ..< m.pos] & m.repl & src[m.pos + m.orig.len .. ^1]
