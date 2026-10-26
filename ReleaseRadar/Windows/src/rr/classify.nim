## Changelog classification: which kinds of change does a release announce?
##
## Pure and allocation-light: the text is lower-cased once and every keyword is looked up with a word-boundary
## check, so "prefix" does not match "fix" and "news" does not match "new". A keyword ending in `*` is a stem
## ("fix*" matches fixes, fixed, fixing), any other keyword must be a whole word or phrase.
import std/strutils

type
  Tag* = enum
    tgSecurity = "SECURITY"
    tgBreaking = "BREAKING"
    tgFeature = "FEATURE"
    tgBugfix = "BUGFIX"
  TagSet* = set[Tag]

const
  SecurityWords = ["security", "vulnerab*", "cve-*", "exploit*", "xss", "csrf", "rce", "remote code execution",
    "privilege escalation", "buffer overflow", "use-after-free", "use after free", "memory leak", "memory corruption",
    "sql injection", "authentication bypass", "auth bypass", "denial of service", "cvss", "advisory", "ghsa-*"]
  BreakingWords = ["breaking", "breaking change*", "backwards incompatible", "backward incompatible", "incompatible",
    "no longer", "removed", "removes", "deprecat*", "dropped support", "drops support", "migration required",
    "must migrate", "requires migration", "major release"]
  FeatureWords = ["added", "adds", "add", "new", "feature*", "introduc*", "support for", "now supports",
    "enhancement*", "implement*", "improv*"]
  BugfixWords = ["fix*", "bug*", "patch*", "regression*", "crash*", "hotfix", "resolve*", "correct*", "workaround"]

func isWordChar(character: char): bool = character in {'a'..'z', '0'..'9', '_'}

func hasKeyword(text, keyword: string): bool =
  ## `text` must already be lower-case.
  let stem = keyword.endsWith('*')
  let pat = if stem: keyword[0 ..< keyword.high] else: keyword
  var i = 0
  while true:
    i = text.find(pat, i)
    if i < 0: return false
    let before = i == 0 or not isWordChar(text[i - 1])
    let after = i + pat.len >= text.len or stem or not isWordChar(text[i + pat.len])
    if before and after: return true
    inc i

func hasAny(text: string, words: openArray[string]): bool =
  for w in words:
    if hasKeyword(text, w): return true

func classify*(title, body: string): TagSet =
  ## Tags for a release. The title and the body are searched together.
  let text = toLowerAscii(title & "\n" & body)
  if hasAny(text, SecurityWords): result.incl tgSecurity
  if hasAny(text, BreakingWords): result.incl tgBreaking
  if hasAny(text, FeatureWords): result.incl tgFeature
  if hasAny(text, BugfixWords): result.incl tgBugfix

func primary*(tags: TagSet): Tag =
  ## The most urgent tag (SECURITY > BREAKING > FEATURE > BUGFIX); BUGFIX for an untagged release is not claimed:
  ## callers check `tags.card == 0` first.
  for tag in Tag:
    if tag in tags: return tag
  tgFeature

func toMask*(tags: TagSet): int =
  for tag in tags: result = result or (1 shl ord(tag))

func fromMask*(mask: int): TagSet =
  for tag in Tag:
    if (mask and (1 shl ord(tag))) != 0: result.incl tag

func label*(tag: Tag): string = "[" & $tag & "]"

func labels*(tags: TagSet): string =
  ## "[SECURITY] [FEATURE]" in urgency order, "" for no tags.
  for tag in Tag:
    if tag in tags:
      if result.len > 0: result.add ' '
      result.add label(tag)

func stripHtml*(text: string): string =
  ## Markup to plain text: tags dropped (block tags become line breaks), the common entities decoded,
  ## whitespace runs collapsed. Feed bodies that are already plain text pass through unchanged.
  var buf: string
  var i = 0
  while i < text.len:
    let character = text[i]
    if character == '<':
      let tagEnd = text.find('>', i)
      if tagEnd < 0: break
      let name = text[i + 1 ..< tagEnd].strip(chars = {'/', ' '}).toLowerAscii
      if name.startsWith("br") or name.startsWith("p") or name.startsWith("li") or name.startsWith("div") or
          name.startsWith("h") and name.len > 1 and name[1] in {'1'..'6'}:
        buf.add '\n'
      i = tagEnd + 1
    elif character == '&':
      let tagEnd = text.find(';', i)
      if tagEnd > 0 and tagEnd - i <= 8:
        let ent = text[i + 1 ..< tagEnd]
        var rep = ""
        case ent
        of "amp": rep = "&"
        of "lt": rep = "<"
        of "gt": rep = ">"
        of "quot": rep = "\""
        of "apos", "#39": rep = "'"
        of "nbsp": rep = " "
        else: discard
        if rep.len > 0:
          buf.add rep
          i = tagEnd + 1
          continue
      buf.add character
      inc i
    else:
      buf.add character
      inc i
  # collapse spaces within a line, drop blank lines
  var lines: seq[string]
  for line in buf.splitLines:
    let tag = line.splitWhitespace.join(" ")
    if tag.len > 0: lines.add tag
  result = lines.join("\n").strip

func versionOf*(title: string): string =
  ## First token of the title that looks like a version ("v2.2.0", "1.4", "2024.10.1-rc1"), "" if none.
  for tok in title.splitWhitespace:
    let tag = tok.strip(chars = {',', ';', ':', '(', ')', '[', ']'})
    var text = tag
    if text.len > 1 and text[0] in {'v', 'V'}: text = text[1 .. ^1]
    if text.len >= 3 and text[0] in {'0'..'9'} and '.' in text and
        text.allCharsInSet({'0'..'9', '.', '-', '_', '+', 'a'..'z', 'A'..'Z'}):
      return tag
