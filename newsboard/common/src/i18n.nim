## Interface language. The program's own texts are English; every other language is a translation catalogue in the
## gettext `.po` format (lang/*.po):
##   * the built-in ones are compiled into the exe (`BuiltInLanguages`), so a plain exe is complete;
##   * further ones are plain files `lang/<code>.po` next to the exe or in the user's data folder (newsboard/lang) -- dropping a
##     file there adds the language (no rebuild); a file with the code of a built-in language replaces it.
## `settings.language` is "auto" (the system display language) or a language code ("de", "fr", "pt-BR" ...).
##
## Use in code: `tr("English text")`, `trf("Found {0} of {1}", found, total)` (placeholders are {0}, {1} ...),
## `trn("{0} story", "{0} stories", count)` (plurals; {0} is the count, extra arguments follow as {1} ...). The
## msgid must be a string literal, so tools/mkpot.nim can collect it. The global state is only for the main thread:
## worker threads (the AI request) get their texts passed in as values (aiservice.PromptTexts).

import std/[tables, strutils, os, algorithm, sequtils]
import ./platform

type
  Catalog* = ref object
    code*, name*: string        # "de", "Deutsch" (the language's own name)
    decimal*: string            # decimal separator for numbers ("." or ",")
    pluralCount: int
    pluralExpr: string          # gettext "plural=" expression over n, evaluated by pluralIndex
    msgs: Table[string, seq[string]]   # msgid -> the translated forms (one entry unless plural)

  LanguageChoice* = tuple[code, name: string]

const
  ContextSeparator* = ""   # msgctxt and msgid are joined by this byte in the lookup key (as in gettext .mo files)
  EnglishCode* = "en"
  AutoSetting* = "auto"
  BuiltInLanguages = [("de", staticRead("../lang/de.po"))]

var
  gCatalogs: seq[Catalog]       # the loaded translations (English is the source text and has none)
  gCurrent: Catalog             # nil = English
  gSetting* = AutoSetting       # the reader's choice: "auto" or a language code
  gCode* = EnglishCode          # what it resolved to

# -- gettext plural expressions ---------------------------------------------------------------------------

proc pluralIndex*(expr: string, n: int): int =
  ## Evaluates a gettext plural rule such as "n != 1" or "n%10==1 && n%100!=11 ? 0 : 1" for `n`.
  ## Unknown or broken expressions give the English rule.
  var pos = 0
  proc skip() =
    while pos < expr.len and expr[pos] in {' ', '\t'}: inc pos
  proc ternary(): int
  proc primary(): int =
    skip()
    if pos >= expr.len: raise newException(ValueError, "end")
    if expr[pos] == '(':
      inc pos
      result = ternary()
      skip()
      if pos < expr.len and expr[pos] == ')': inc pos
    elif expr[pos] == 'n':
      inc pos; result = n
    elif expr[pos].isDigit:
      while pos < expr.len and expr[pos].isDigit:
        result = result * 10 + (ord(expr[pos]) - ord('0')); inc pos
    elif expr[pos] == '!':
      inc pos; result = if primary() == 0: 1 else: 0
    else: raise newException(ValueError, "unexpected " & expr[pos])
  proc multiplicative(): int =
    result = primary()
    while true:
      skip()
      if pos < expr.len and expr[pos] in {'%', '*', '/'}:
        let operator = expr[pos]; inc pos
        let right = primary()
        case operator
        of '%': result = (if right == 0: 0 else: result mod right)
        of '*': result = result * right
        else: result = (if right == 0: 0 else: result div right)
      else: break
  proc additive(): int =
    result = multiplicative()
    while true:
      skip()
      if pos < expr.len and expr[pos] in {'+', '-'}:
        let operator = expr[pos]; inc pos
        let right = multiplicative()
        result = if operator == '+': result + right else: result - right
      else: break
  proc relational(): int =
    result = additive()
    while true:
      skip()
      if pos < expr.len and expr[pos] in {'<', '>'}:
        let operator = expr[pos]; inc pos
        let orEqual = pos < expr.len and expr[pos] == '='
        if orEqual: inc pos
        let right = additive()
        result = int((operator == '<' and (result < right or (orEqual and result == right))) or
                     (operator == '>' and (result > right or (orEqual and result == right))))
      else: break
  proc equality(): int =
    result = relational()
    while true:
      skip()
      if pos + 1 < expr.len and expr[pos + 1] == '=' and expr[pos] in {'=', '!'}:
        let isEqual = expr[pos] == '='
        pos += 2
        let right = relational()
        result = int((result == right) == isEqual)
      else: break
  proc andOp(): int =
    result = equality()
    while true:
      skip()
      if pos + 1 < expr.len and expr[pos] == '&' and expr[pos + 1] == '&':
        pos += 2
        let right = equality()
        result = int(result != 0 and right != 0)
      else: break
  proc orOp(): int =
    result = andOp()
    while true:
      skip()
      if pos + 1 < expr.len and expr[pos] == '|' and expr[pos + 1] == '|':
        pos += 2
        let right = andOp()
        result = int(result != 0 or right != 0)
      else: break
  proc ternary(): int =
    let condition = orOp()
    skip()
    if pos < expr.len and expr[pos] == '?':
      inc pos
      let whenTrue = ternary()
      skip()
      if pos < expr.len and expr[pos] == ':': inc pos
      let whenFalse = ternary()
      result = if condition != 0: whenTrue else: whenFalse
    else: result = condition
  try:
    result = max(0, ternary())
  except ValueError:
    result = int(n != 1)

# -- reading .po files ----------------------------------------------------------------------------------------

proc unescapePo(text: string): string =
  var pos = 0
  while pos < text.len:
    if text[pos] == '\\' and pos + 1 < text.len:
      inc pos
      case text[pos]
      of 'n': result.add('\n')
      of 't': result.add('\t')
      of 'r': result.add('\r')
      of '"': result.add('"')
      of '\\': result.add('\\')
      else: result.add('\\'); result.add(text[pos])
    else:
      result.add(text[pos])
    inc pos

proc quotedPart(line: string): string =
  ## The text of a line that holds one "quoted string" (after a keyword or alone); "" if there is none.
  let first = line.find('"')
  let last = line.rfind('"')
  if first >= 0 and last > first: unescapePo(line[first + 1 ..< last]) else: ""

proc parsePo*(text: string, code: string = ""): Catalog =
  ## A catalogue from the text of a .po file. Untranslated (empty) and "fuzzy" entries are left out, so
  ## those texts stay English. `code` is used when the header has no "Language:" line.
  let catalog = Catalog(code: code, decimal: ".", pluralCount: 2, pluralExpr: "n != 1", msgs: initTable[string, seq[string]]())
  var
    msgid, context = ""
    forms: seq[string]
    target = 0               # 0 = none, 1 = msgid, 2 = msgid_plural, 3 = msgstr[...] , 4 = msgctxt
    formIndex = 0
    fuzzy = false
    started = false
  proc flush() =
    if started:
      if msgid.len == 0:     # the header
        for line in (if forms.len > 0: forms[0] else: "").splitLines():
          let colon = line.find(':')
          if colon <= 0: continue
          let key = line[0 ..< colon].strip().toLowerAscii()
          let value = line[colon + 1 .. ^1].strip()
          case key
          of "language":
            if value.len > 0: catalog.code = value.replace('_', '-')
          of "x-language-name": catalog.name = value
          of "x-decimal-separator":
            if value.len > 0: catalog.decimal = value
          of "plural-forms":
            for part in value.split(';'):
              let piece = part.strip()
              if piece.startsWith("nplurals="):
                try: catalog.pluralCount = parseInt(piece[9 .. ^1].strip())
                except ValueError: discard
              elif piece.startsWith("plural="): catalog.pluralExpr = piece[7 .. ^1].strip()
          else: discard
      elif not fuzzy and forms.anyIt(it.len > 0) and not forms.anyIt(it.len == 0):
        catalog.msgs[(if context.len > 0: context & ContextSeparator & msgid else: msgid)] = forms
    msgid = ""; context = ""; forms = @[]; target = 0; formIndex = 0; fuzzy = false; started = false
  for rawLine in text.splitLines():
    let line = rawLine.strip()
    if line.len == 0:
      flush(); continue
    if line.startsWith("#"):
      if line.startsWith("#,") and "fuzzy" in line:
        if not started or target == 0: fuzzy = true
      elif started and target != 0 and line.startsWith("#~"): discard
      continue
    if line.startsWith("msgctxt"):
      if started and target == 3: flush()
      started = true; target = 4; context = quotedPart(line)
    elif line.startsWith("msgid_plural"):
      target = 2
    elif line.startsWith("msgid"):
      if started and target == 3: flush()
      started = true; target = 1; msgid = quotedPart(line)
    elif line.startsWith("msgstr"):
      target = 3
      formIndex = 0
      if line.startsWith("msgstr["):
        let close = line.find(']')
        try: formIndex = parseInt(line[7 ..< close]) except ValueError: formIndex = 0
      while forms.len <= formIndex: forms.add("")
      forms[formIndex] = quotedPart(line)
    elif line.startsWith("\""):
      case target
      of 1: msgid.add(quotedPart(line))
      of 3:
        while forms.len <= formIndex: forms.add("")
        forms[formIndex].add(quotedPart(line))
      of 4: context.add(quotedPart(line))
      else: discard
  flush()
  if catalog.name.len == 0: catalog.name = catalog.code
  catalog

# -- the language registry ----------------------------------------------------------------------------------

proc addCatalog(catalog: Catalog) =
  if catalog.code.len == 0: return
  for index, existing in gCatalogs:
    if cmpIgnoreCase(existing.code, catalog.code) == 0:
      gCatalogs[index] = catalog; return
  gCatalogs.add(catalog)

proc registerCatalog*(catalog: Catalog) =
  ## Adds (or replaces) a language from outside the file system -- for tests and tools.
  addCatalog(catalog)

proc translated*(catalog: Catalog, msgid: string, context: string = ""): bool =
  catalog.msgs.hasKey(if context.len > 0: context & ContextSeparator & msgid else: msgid)

proc keys*(catalog: Catalog): seq[string] =
  ## The lookup keys (msgid, or context + ContextSeparator + msgid) of all translated texts.
  toSeq(catalog.msgs.keys)

proc loadLanguageDir*(dir: string) =
  ## Adds every `*.po` file of `dir` (the file name without extension is the code unless the header names one).
  if not dirExists(dir): return
  for path in walkFiles(dir / "*.po"):
    try:
      addCatalog(parsePo(readFile(path), splitFile(path).name.replace('_', '-')))
    except CatchableError, IOError:
      discard   # an unreadable file is just not a language

proc languageChoices*(): seq[LanguageChoice] =
  ## English first, then the loaded translations by name.
  result.add((EnglishCode, "English"))
  var others = gCatalogs.mapIt((code: it.code, name: it.name))
  others.sort(proc (first, second: LanguageChoice): int = cmpIgnoreCase(first.name, second.name))
  result.add(others)

proc matchLanguage*(locale: string, codes: seq[string]): string =
  ## The best of `codes` for a locale name such as "de-AT" or "pt-BR": the same code, else the same
  ## language ("de-AT" -> "de", "pt-PT" -> "pt-BR"), else English.
  let wanted = locale.replace('_', '-').toLowerAscii()
  let primary = wanted.split('-')[0]
  for code in codes:
    if code.toLowerAscii() == wanted: return code
  for code in codes:
    if code.toLowerAscii() == primary: return code
  for code in codes:
    if code.toLowerAscii().split('-')[0] == primary: return code
  EnglishCode

proc systemLocale*(): string =
  ## The display language as a locale name ("de-DE", "en-US"): from the platform hook, else from the environment.
  {.cast(gcsafe).}:
    if localeHook != nil:
      let fromHook = localeHook()
      if fromHook.len > 0: return fromHook
  for name in ["LC_ALL", "LC_MESSAGES", "LANGUAGE", "LANG"]:
    var value = getEnv(name).split(':')[0]
    value = value.split('.')[0].split('@')[0]       # "de_DE.UTF-8" -> "de_DE"
    if value.len > 0 and value notin ["C", "POSIX"]: return value.replace('_', '-')
  EnglishCode

proc resolveCode*(setting: string, system: string): string =
  ## "auto" -> the system language; a known code stays; an unknown code (the file was removed) -> like "auto".
  let codes = languageChoices().mapIt(it.code)
  if setting.len > 0 and setting != AutoSetting:
    for code in codes:
      if cmpIgnoreCase(code, setting) == 0: return code
  matchLanguage(system, codes)

proc applyCode(code: string) =
  gCode = code
  gCurrent = nil
  for catalog in gCatalogs:
    if cmpIgnoreCase(catalog.code, code) == 0: gCurrent = catalog

proc setLanguage*(setting: string, system: string = "") =
  ## `system` is the locale name; "" asks the system.
  gSetting = if setting.len == 0: AutoSetting else: setting
  applyCode(resolveCode(gSetting, if system.len > 0: system else: systemLocale()))

proc initLanguages*(setting: string, dirs: seq[string] = @[]) =
  ## At start: the built-in languages, then the files of `dirs` (later ones win), then the choice.
  gCatalogs = @[]
  for (code, text) in BuiltInLanguages: addCatalog(parsePo(text, code))
  for dir in dirs: loadLanguageDir(dir)
  setLanguage(setting)

proc refreshSystemLanguage*() =
  ## System display language changed: only matters while the setting is "auto".
  if gSetting == AutoSetting: setLanguage(AutoSetting)

# -- translating -----------------------------------------------------------------------------------------------

proc lookup(msgid: string): seq[string] =
  if gCurrent != nil: gCurrent.msgs.getOrDefault(msgid) else: @[]

proc substitute(text: string, args: openArray[string]): string =
  if args.len == 0 or '{' notin text: return text
  result = text
  for index, value in args: result = result.replace("{" & $index & "}", value)

proc tr*(msgid: string): string =
  ## The text in the current language; the msgid itself (English) when it has no translation.
  let forms = lookup(msgid)
  if forms.len > 0 and forms[0].len > 0: forms[0] else: msgid

proc trc*(context, msgid: string): string =
  ## `tr` for a text whose meaning depends on where it is used (msgctxt in the .po file), e.g. the labels of the AI request.
  let forms = lookup(context & ContextSeparator & msgid)
  if forms.len > 0 and forms[0].len > 0: forms[0] else: msgid

proc trf*(msgid: string, args: varargs[string, `$`]): string =
  ## `tr` with {0}, {1} ... replaced by the arguments (a translation may reorder them).
  substitute(tr(msgid), args)

proc trn*(singular, pluralForm: string, count: int, args: varargs[string, `$`]): string =
  ## A text with a count: `{0}` is the count, further arguments are {1} ...
  var text = if count == 1: singular else: pluralForm
  let forms = lookup(singular)
  if forms.len > 0:
    let index = min(pluralIndex(gCurrent.pluralExpr, count), forms.len - 1)
    if forms[index].len > 0: text = forms[index]
  substitute(text, @[$count] & @args)

proc decimalSeparator*(): string =
  if gCurrent != nil: gCurrent.decimal else: "."

proc currentCode*(): string = gCode

proc languageName*(): string =
  ## The current language's own name ("English", "Deutsch"): the language the AI is asked to write in.
  if gCurrent != nil: gCurrent.name else: "English"

proc languageSetting*(): string = gSetting
