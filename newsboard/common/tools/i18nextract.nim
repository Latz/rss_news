## Finds every translatable text of the program: the string literals passed to tr / trf / trn / trc (src/i18n.nim)
## and writes them as a gettext template (lang/newsboard.pot). Used by tools/mkpot.nim and by the tests, which check
## that the template is current and that the German catalogue has no gaps and no leftovers.

import std/[strutils, os, algorithm, tables]

type
  Message* = object
    context*, msgid*, plural*: string
    files*: seq[string]            # where it is used (file names, without the folders)

const
  CallNames = ["tr", "trf", "trn", "trc"]
  Notes = {
    "MMM d": "Date format of the stories older than two days (Nim date pattern: d = day, M = month number, MMM = English month name)",
    "MMM d HH:mm:ss": "Date and time format of the debug report (Nim date pattern, see the other date format)",
    "{0} min ago": "Age of a story in the AI request; {0} = number",
    "Time": "Label of the time line in the AI request, e.g. \"Time: 2026-10-07 13:34 Wednesday\"",
    "New": "Label of the list of new stories in the AI request",
    "Known (story_ref only)": "Label of the list of already known stories in the AI request"}.toTable

proc isIdentChar(character: char): bool = character in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

type Scanner = object
  text: string
  pos: int
  file: string

proc lineOf(scanner: Scanner): int = scanner.text[0 ..< min(scanner.pos, scanner.text.len)].count('\n') + 1

proc skipSpace(scanner: var Scanner) =
  while scanner.pos < scanner.text.len and scanner.text[scanner.pos] in {' ', '\t', '\r', '\n'}: inc scanner.pos

proc readLiteral(scanner: var Scanner): string =
  ## One string literal ("...", """...""") possibly joined with `&` to more of them. Raises ValueError otherwise.
  while true:
    scanner.skipSpace()
    let text = scanner.text
    if scanner.pos >= text.len or text[scanner.pos] != '"':
      raise newException(ValueError, scanner.file & "(" & $scanner.lineOf & "): the text of tr/trf/trn/trc must be a string literal")
    if text.continuesWith("\"\"\"", scanner.pos):
      var pos = scanner.pos + 3
      let closing = text.find("\"\"\"", pos)
      if closing < 0: raise newException(ValueError, scanner.file & ": unterminated string")
      var last = closing
      while last + 3 < text.len and text[last + 3] == '"': inc last   # content may end in quotes: """ab"""" is ab"
      result.add(text[pos ..< last])
      scanner.pos = last + 3
    else:
      inc scanner.pos
      while scanner.pos < text.len and text[scanner.pos] != '"':
        if text[scanner.pos] == '\\' and scanner.pos + 1 < text.len:
          inc scanner.pos
          case text[scanner.pos]
          of 'n': result.add('\n')
          of 't': result.add('\t')
          of 'r': result.add('\r')
          of '"': result.add('"')
          of '\'': result.add('\'')
          of '\\': result.add('\\')
          else: raise newException(ValueError, scanner.file & "(" & $scanner.lineOf & "): unsupported escape \\" & text[scanner.pos])
        else:
          result.add(text[scanner.pos])
        inc scanner.pos
      inc scanner.pos
    var after = scanner.pos
    while after < text.len and text[after] in {' ', '\t', '\r', '\n'}: inc after
    if after < text.len and text[after] == '&':
      scanner.pos = after + 1
      scanner.skipSpace()
      if scanner.pos < text.len and text[scanner.pos] == '"': continue
      raise newException(ValueError, scanner.file & "(" & $scanner.lineOf & "): a text may only be joined with other literals")
    break

proc skipComma(scanner: var Scanner) =
  scanner.skipSpace()
  if scanner.pos < scanner.text.len and scanner.text[scanner.pos] == ',': inc scanner.pos
  else: raise newException(ValueError, scanner.file & "(" & $scanner.lineOf & "): the second text of trn/trc must follow a comma")

proc extractMessages*(source: string, file: string): seq[Message] =
  ## The messages of one source file in order of appearance. Raises ValueError for a call whose text is not a literal.
  var scanner = Scanner(text: source, pos: 0, file: file)
  let text = source
  while scanner.pos < text.len:
    let character = text[scanner.pos]
    if character == '#':
      if scanner.pos + 1 < text.len and text[scanner.pos + 1] == '[':     # block comment, may nest
        var depth = 0
        while scanner.pos < text.len:
          if text.continuesWith("#[", scanner.pos): inc depth; scanner.pos += 2
          elif text.continuesWith("]#", scanner.pos):
            dec depth; scanner.pos += 2
            if depth == 0: break
          else: inc scanner.pos
      else:
        while scanner.pos < text.len and text[scanner.pos] != '\n': inc scanner.pos
    elif character == '"':
      if text.continuesWith("\"\"\"", scanner.pos):
        let closing = text.find("\"\"\"", scanner.pos + 3)
        var last = if closing < 0: text.high else: closing
        while last + 3 < text.len and text[last + 3] == '"': inc last
        scanner.pos = last + 3
      else:
        inc scanner.pos
        while scanner.pos < text.len and text[scanner.pos] != '"':
          if text[scanner.pos] == '\\': inc scanner.pos
          inc scanner.pos
        inc scanner.pos
    elif character == '\'':
      if scanner.pos > 0 and isIdentChar(text[scanner.pos - 1]):       # a number suffix such as 0'f32
        inc scanner.pos
      else:                                                            # a character literal such as '"' or '\n'
        inc scanner.pos
        if scanner.pos < text.len and text[scanner.pos] == '\\': inc scanner.pos
        inc scanner.pos
        while scanner.pos < text.len and text[scanner.pos] != '\'' and text[scanner.pos] != '\n': inc scanner.pos
        inc scanner.pos
    elif character in {'a'..'z', 'A'..'Z', '_'}:
      let start = scanner.pos
      while scanner.pos < text.len and isIdentChar(text[scanner.pos]): inc scanner.pos
      let name = text[start ..< scanner.pos]
      let afterDot = start > 0 and text[start - 1] == '.'
      if name in CallNames and not afterDot and scanner.pos < text.len and text[scanner.pos] == '(':
        inc scanner.pos
        var message = Message(files: @[file.extractFilename()])
        case name
        of "trc":
          message.context = scanner.readLiteral()
          scanner.skipComma()
          message.msgid = scanner.readLiteral()
        of "trn":
          message.msgid = scanner.readLiteral()
          scanner.skipComma()
          message.plural = scanner.readLiteral()
        else:
          message.msgid = scanner.readLiteral()
        result.add(message)
    else:
      inc scanner.pos

proc sourceDirs*(commonDir: string): seq[string] =
  ## The source folders whose texts go into one template: common/src and, if present, the Windows, Linux and
  ## Wayland programs.
  for dir in [commonDir / "src", commonDir.parentDir / "Windows" / "src", commonDir.parentDir / "Linux" / "src",
              commonDir.parentDir / "Wayland" / "src"]:
    if dirExists(dir): result.add(dir)

proc extractAll*(srcDirs: openArray[string]): seq[Message] =
  ## All messages of the .nim files below `srcDirs`, merged by (context, msgid) in order of first appearance.
  var files: seq[string]
  for srcDir in srcDirs:
    for path in walkDirRec(srcDir):
      if path.endsWith(".nim") and path.extractFilename != "i18n.nim": files.add(path)   # i18n.nim defines tr, it does not use it
  files.sort()
  var index = initTable[string, int]()
  for path in files:
    for message in extractMessages(readFile(path), path):
      let key = message.context & "\x04" & message.msgid
      if key in index:
        let found = index[key]
        if message.files[0] notin result[found].files: result[found].files.add(message.files[0])
        if result[found].plural.len == 0: result[found].plural = message.plural
      else:
        index[key] = result.len
        result.add(message)

proc poQuote(text: string): string =
  ## A PO string, split after each line break the way gettext does.
  proc escape(part: string): string =
    for character in part:
      case character
      of '\n': result.add("\\n")
      of '\t': result.add("\\t")
      of '\r': result.add("\\r")
      of '"': result.add("\\\"")
      of '\\': result.add("\\\\")
      else: result.add(character)
  if '\n' notin text and text.len < 70: return "\"" & escape(text) & "\""
  result = "\"\""
  var line = ""
  for character in text:
    line.add(character)
    if character == '\n':
      result.add("\n\"" & escape(line) & "\""); line = ""
  if line.len > 0: result.add("\n\"" & escape(line) & "\"")

proc potText*(messages: seq[Message]): string =
  result = "# Newsboard translation template. Copy it to <language code>.po (for example fr.po), fill in the msgstr lines\n" &
           "# and put the file in the `lang` folder next to newsboard.exe. See Translating.md.\n" &
           "# Generated by tools/mkpot.nim -- do not edit.\n" &
           "msgid \"\"\nmsgstr \"\"\n" &
           "\"Project-Id-Version: Newsboard\\n\"\n" &
           "\"Language: \\n\"\n" &
           "\"X-Language-Name: \\n\"\n" &
           "\"X-Decimal-Separator: .\\n\"\n" &
           "\"MIME-Version: 1.0\\n\"\n" &
           "\"Content-Type: text/plain; charset=UTF-8\\n\"\n" &
           "\"Content-Transfer-Encoding: 8bit\\n\"\n" &
           "\"Plural-Forms: nplurals=2; plural=(n != 1);\\n\"\n"
  for message in messages:
    result.add("\n")
    if message.msgid in Notes:
      result.add("#. " & Notes[message.msgid] & "\n")
    result.add("#: " & message.files.join(" ") & "\n")
    if message.context.len > 0: result.add("msgctxt " & poQuote(message.context) & "\n")
    result.add("msgid " & poQuote(message.msgid) & "\n")
    if message.plural.len > 0:
      result.add("msgid_plural " & poQuote(message.plural) & "\n")
      result.add("msgstr[0] \"\"\nmsgstr[1] \"\"\n")
    else:
      result.add("msgstr \"\"\n")
