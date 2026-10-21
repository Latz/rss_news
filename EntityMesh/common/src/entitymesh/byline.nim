## Feed bylines ("By Jane Doe and John Roe", "dpa/afp, Anna Muster") into the people who wrote the article.
## Agencies, desks, e-mail addresses and anything that does not look like a name are dropped.
import std/[strutils, unicode]

const
  AuthorPrefix* = "✍ "        ## canonical_name of an author entity: kept apart from a PERSON of the same name
  MaxWords = 4
  NotPeople = ["dpa", "afp", "ap", "reuters", "kna", "epd", "sid", "rtr", "apa", "ots", "bloomberg", "redaktion",
               "newsroom", "staff", "editorial", "editors", "editor", "agency", "agentur", "agenturen", "online",
               "team", "desk", "admin", "administrator", "webmaster", "press", "presse", "unknown", "anonymous",
               "guest", "gastbeitrag", "correspondent", "korrespondent", "news", "nachrichten", "spiegel", "zeit",
               "tagesschau", "heise", "bbc", "npr", "guardian", "aljazeera", "dw"]

proc displayName*(canonical: string): string =
  ## The name to show: an author's without the prefix.
  if canonical.startsWith(AuthorPrefix): canonical[AuthorPrefix.len .. ^1] else: canonical

proc cleanName(raw: string): string =
  var s = raw.strip(chars = Whitespace + {'.', ':', '-', '|', '/', '(', ')', '"', '\''})
  for p in ["von ", "by ", "text: ", "text ", "autor: ", "author: "]:
    if s.toLowerAscii.startsWith(p): s = s[p.len .. ^1].strip
  let words = strutils.splitWhitespace(s)
  if words.len == 0 or words.len > MaxWords: return ""
  if '@' in s or "://" in s or "www." in s.toLowerAscii: return ""
  for w in words:
    let low = w.toLowerAscii
    for piece in low.split('/'):                          # "AFP/dpa"
      if piece.strip(chars = {'.', ','}) in NotPeople: return ""
    for tld in [".de", ".com", ".org", ".net", ".uk"]:
      if low.endsWith(tld): return ""
  if words.len == 1 and s.runeLen < 3: return ""
  if not s.runeAt(0).isUpper: return ""                   # a name starts with a capital
  words.join(" ")

proc splitByline*(byline: string): seq[string] =
  ## The people of a byline, each once, in order.
  var s = byline.multiReplace(("&amp;", "&"), (" und ", ","), (" and ", ","), (" & ", ","), (";", ","),
                              (" mit ", ","), (" with ", ","), ("\n", ","))
  for part in s.split(','):
    let n = cleanName(part)
    if n.len > 0 and n notin result: result.add n
